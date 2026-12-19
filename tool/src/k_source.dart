import 'dart:convert';
import 'dart:io';

const concordSubmodulePath = 'concord';
const concordSubmoduleUrl = 'https://github.com/kyndexx/concord-k.git';
const prismUiSubmodulePath = 'plugins/prism_ui';
const prismUiSubmoduleUrl = 'https://github.com/chen08209/prism_ui.git';

const expectedSubmodules = <String, ({String path, String url})>{
  'concord': (path: concordSubmodulePath, url: concordSubmoduleUrl),
  'plugins/prism_ui': (path: prismUiSubmodulePath, url: prismUiSubmoduleUrl),
};

class GitSubmodule {
  const GitSubmodule({
    required this.name,
    required this.path,
    required this.url,
    this.branch,
  });

  final String name;
  final String path;
  final String url;
  final String? branch;
}

Map<String, GitSubmodule> parseGitmodules(String source) {
  final result = <String, GitSubmodule>{};
  String? name;
  var path = '';
  var url = '';
  String? branch;

  void flush() {
    if (name == null) return;
    result[name] = GitSubmodule(
      name: name,
      path: path,
      url: url,
      branch: branch,
    );
  }

  for (final raw in const LineSplitter().convert(source)) {
    final line = raw.trim();
    if (line.isEmpty || line.startsWith('#') || line.startsWith(';')) {
      continue;
    }
    final section = RegExp(r'^\[submodule\s+"([^"]+)"\]$').firstMatch(line);
    if (section != null) {
      flush();
      name = section[1];
      path = '';
      url = '';
      branch = null;
      continue;
    }
    if (line.startsWith('[')) {
      flush();
      name = null;
      continue;
    }
    if (name == null) continue;
    final equals = line.indexOf('=');
    if (equals < 0) continue;
    final key = line.substring(0, equals).trim();
    final value = _unquote(line.substring(equals + 1).trim());
    switch (key) {
      case 'path':
        path = value;
        break;
      case 'url':
        url = value;
        break;
      case 'branch':
        branch = value;
        break;
    }
  }
  flush();
  return result;
}

String _unquote(String value) {
  if (value.length >= 2 && value.startsWith('"') && value.endsWith('"')) {
    return value.substring(1, value.length - 1);
  }
  return value;
}

String _join(String root, String relative) {
  final separator = Platform.pathSeparator;
  final trimmed = root.endsWith(separator)
      ? root.substring(0, root.length - separator.length)
      : root;
  return '$trimmed$separator${relative.replaceAll('/', separator)}';
}

String joinPath(String root, String relative) => _join(root, relative);

String normalizeRemoteUrl(String url) {
  final trimmed = url.trim();
  final uri = Uri.tryParse(trimmed);
  if (uri == null ||
      !uri.hasScheme ||
      (uri.scheme != 'https' && uri.scheme != 'http')) {
    return trimmed;
  }
  final port = uri.hasPort ? ':${uri.port}' : '';
  return '${uri.scheme}://${uri.host}$port${uri.path}';
}

ProcessResult _git(String directory, List<String> arguments) {
  return Process.runSync(
    'git',
    ['-C', directory, ...arguments],
    stdoutEncoding: utf8,
    stderrEncoding: utf8,
  );
}

List<String> validateSubmoduleConfig(String root) {
  final failures = <String>[];
  final file = File(_join(root, '.gitmodules'));
  if (!file.existsSync()) {
    return ['.gitmodules is missing'];
  }
  final modules = parseGitmodules(file.readAsStringSync());
  for (final expected in expectedSubmodules.entries) {
    final module = modules[expected.key];
    if (module == null) {
      failures.add('.gitmodules lacks submodule "${expected.key}"');
      continue;
    }
    if (module.path != expected.value.path) {
      failures.add(
        'submodule "${expected.key}" path is "${module.path}", '
        'expected "${expected.value.path}"',
      );
    }
    if (module.url != expected.value.url) {
      failures.add(
        'submodule "${expected.key}" url is "${module.url}", '
        'expected "${expected.value.url}"',
      );
    }
  }
  final expectedPaths = {
    for (final expected in expectedSubmodules.values) expected.path,
  };
  for (final module in modules.values) {
    if (expectedPaths.contains(module.path) &&
        !expectedSubmodules.containsKey(module.name)) {
      failures.add(
        'submodule "${module.name}" claims reserved path "${module.path}"',
      );
    }
  }
  return failures;
}

({String? commit, String? error}) readGitlink(String root, String path) {
  final result = _git(root, ['ls-files', '--stage', '--', path]);
  if (result.exitCode != 0) {
    return (
      commit: null,
      error:
          'git ls-files failed for $path: ${result.stderr.toString().trim()}',
    );
  }
  final lines = (result.stdout as String)
      .split(RegExp(r'\r?\n'))
      .where((line) => line.isNotEmpty)
      .toList();
  if (lines.length != 1) {
    return (
      commit: null,
      error: '$path is not a single gitlink entry (${lines.length} found)',
    );
  }
  final match = RegExp(
    r'^(\d{6}) ([0-9a-f]{40}) (\d)\t(.+)$',
  ).firstMatch(lines.single);
  if (match == null ||
      match[1] != '160000' ||
      match[3] != '0' ||
      match[4] != path) {
    return (commit: null, error: '$path is not a mode 160000 gitlink');
  }
  return (commit: match[2], error: null);
}

List<String> validateGitlinks(String root) {
  final failures = <String>[];
  for (final expected in expectedSubmodules.values) {
    final link = readGitlink(root, expected.path);
    if (link.error != null) failures.add(link.error!);
  }
  return failures;
}

List<String> validateSubmoduleCheckouts(String root) {
  final failures = <String>[];
  for (final expected in expectedSubmodules.entries) {
    final path = expected.value.path;
    final link = readGitlink(root, path);
    if (link.error != null) {
      failures.add(link.error!);
      continue;
    }
    final directory = Directory(_join(root, path));
    if (!directory.existsSync()) {
      failures.add('submodule "${expected.key}" is not checked out at $path');
      continue;
    }
    final head = _git(directory.path, ['rev-parse', 'HEAD']);
    if (head.exitCode != 0) {
      failures.add(
        'submodule "${expected.key}" has no readable HEAD: '
        '${head.stderr.toString().trim()}',
      );
    } else if ((head.stdout as String).trim() != link.commit) {
      failures.add(
        'submodule "${expected.key}" HEAD ${(head.stdout as String).trim()} '
        'does not match gitlink ${link.commit}',
      );
    }
    final remote = _git(directory.path, ['remote', 'get-url', 'origin']);
    if (remote.exitCode != 0) {
      failures.add(
        'submodule "${expected.key}" has no origin remote: '
        '${remote.stderr.toString().trim()}',
      );
    } else if (normalizeRemoteUrl(remote.stdout as String) !=
        expected.value.url) {
      failures.add(
        'submodule "${expected.key}" origin is '
        '"${normalizeRemoteUrl(remote.stdout as String)}", '
        'expected "${expected.value.url}"',
      );
    }
  }
  return failures;
}

List<String> validateConcordFork(String root) {
  final failures = <String>[];
  final schemaFile = File(
    _join(root, '$concordSubmodulePath/schema/config-schema.json'),
  );
  if (!schemaFile.existsSync()) {
    failures.add('${schemaFile.path} is missing');
  } else {
    try {
      final schema = jsonDecode(schemaFile.readAsStringSync());
      final proxyTypes = (schema as Map<String, Object?>)['proxy-types'];
      final hasLeigod =
          proxyTypes is Map &&
          proxyTypes.values.any(
            (tier) => tier is List && tier.contains('leigod'),
          );
      if (!hasLeigod) {
        failures.add('concord config schema lacks the leigod proxy type');
      }
    } on Object catch (error) {
      failures.add('concord config schema cannot be read: $error');
    }
  }
  for (final relative in const [
    '$concordSubmodulePath/crates/config/src/proxy/parse/leigod.rs',
    '$concordSubmodulePath/crates/proxy/src/leigod/mod.rs',
  ]) {
    if (!File(_join(root, relative)).existsSync()) {
      failures.add('$relative is missing');
    }
  }
  return failures;
}

List<String> validateProtocolSchema(String root) {
  final failures = <String>[];
  final file = File(_join(root, '$concordSubmodulePath/schema/api.json'));
  if (!file.existsSync()) {
    return ['${file.path} is missing'];
  }
  try {
    final document = jsonDecode(file.readAsStringSync());
    if (document is! Map<String, Object?>) {
      return ['${file.path} is not a JSON object'];
    }
    final methods = document['methods'];
    if (methods is! List || methods.isEmpty) {
      failures.add('${file.path} has no methods');
    } else {
      final names = <String>{};
      for (final (index, method) in methods.indexed) {
        final name = method is Map ? method['name'] : null;
        if (name is! String || name.isEmpty) {
          failures.add('${file.path} method $index has no name');
        } else if (!names.add(name)) {
          failures.add('${file.path} repeats method $name');
        }
      }
    }
    final limits = document['limits'];
    if (limits is! Map || limits.isEmpty) {
      failures.add('${file.path} has no limits');
    } else {
      for (final entry in limits.entries) {
        if (entry.value is! int || (entry.value as int) <= 0) {
          failures.add('${file.path} limit ${entry.key} is not positive');
        }
      }
    }
    final definitions = document[r'$defs'];
    if (definitions is! Map || definitions.isEmpty) {
      failures.add('${file.path} has no \$defs');
    }
  } on Object catch (error) {
    failures.add('${file.path} cannot be parsed: $error');
  }
  return failures;
}

Map<String, ({String url, String? commit})> readSubmoduleSources(String root) {
  final configFile = File(_join(root, '.gitmodules'));
  final modules = configFile.existsSync()
      ? parseGitmodules(configFile.readAsStringSync())
      : const <String, GitSubmodule>{};
  final result = <String, ({String url, String? commit})>{};
  for (final expected in expectedSubmodules.entries) {
    final directory = Directory(_join(root, expected.value.path));
    final head = directory.existsSync()
        ? _git(directory.path, ['rev-parse', 'HEAD'])
        : null;
    final configured = modules[expected.key]?.url;
    final url = configured != null && configured.isNotEmpty
        ? configured
        : expected.value.url;
    final commit = head != null && head.exitCode == 0
        ? (head.stdout as String).trim()
        : null;
    result[expected.key] = (url: url, commit: commit);
  }
  return result;
}
