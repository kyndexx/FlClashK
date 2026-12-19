# FlClash K 离线发布准备

`tool/k_release.py` 是仅用 Python 标准库、离线运行的发布准备工具。它只读取指定 Git 对象和显式 CI artifact ZIP，不访问网络、不读取凭据、不安装、不上传、不发布、不打标签、不提交或推送。公开操作由维护者在独立复核和人工批准后，通过 GitHub API 对 `kyndexx/FlClashK` 执行；自动构建与发布始终分开。

## 工具支持范围与边界

- 当前 `prepare` 面向 `kyndexx/FlClashK` 的 Windows amd64 未签名桌面预发布，只输出经核验的安装器、校验和与脱敏来源三件文件；实际公开范围由维护者按项目发布政策另行确认。
- `verify` 兼容四平台 CI 资产结构校验：`windows-amd64`、`windows-arm64`、`macos-amd64`、`macos-arm64`、`linux-amd64`、`linux-arm64`、`android`（仅非 debug 的发布资产）。
- `prepare` 仅支持 `windows-amd64`，输出目录必须为空或不存在，且只写：
  - `FlClashK-<version>-windows-amd64-setup.exe`
  - `FlClashK-<version>-SHA256SUMS`（只包含上述安装器一行）
  - `provenance.json`（脱敏来源）
- 本工具不准备或上传稳定版、其他平台、内核、Android APK 或服务端镜像；不删除旧 Release/资产/标签；不触碰上游或 `concord-net`。Android、macOS、Linux 资产仅支持 `verify` 校验，不由本工具输出或上传。

## K 标签与递增序号

- 版本格式固定为 `vX.Y.Z-k.N`，`N` 为正整数（无前导零）；首版为 `v0.9.6-k.1`。
- `K.N` 是本仓独立的单调递增序列，升级上游绝不重置或复用：例如 `v0.9.6-k.1` → `v0.9.6-k.2` → `v0.9.7-k.3` → `v1.0.0-k.4`。每个仓库各自独立计数，不借用其他仓库的序号。
- 工具按整数比较 `K.N`：目标必须是已有最大 `K.N + 1`（无已有 K 标签时为 `k.1`），目标已存在、降低、复用、跳号、已有 K 标签序号重复或 K 形式畸形都会拒绝；旧的非 K 标签（如 `-pre.N`、`-rs.N`）忽略。
- 完整标签列表默认来自仓库本地 `git tag --list`；也可用 `--existing-tags-file <file>` 传入一行一个标签的完整快照（空行和 `#` 注释忽略）。工具离线运行，不联网补全标签，也无法检测本地列表是否遗漏远端标签；发布前维护者必须同步并核对远端全部标签（如通过 GitHub API 分页查询全部 tags，或 `git ls-remote --tags origin` 核对；使用 `git fetch --tags` 后复查本地列表），将完整列表交给工具；缺标签导致的序号错误由远端同步与人工核对负责拦截。
- **GitHub `prerelease` 属性独立于标签**：K 标签是候选版和稳定版共用的版本格式，不能从 `-k.N` 推断是否为预发布。候选版发布时必须显式设置 `prerelease: true`，稳定版发布时必须显式设置 `prerelease: false`；创建草稿和发布时都要核对这两个属性，见下文 API 步骤。

## CLI

默认 `--repo` 为工具所在仓库的 checkout；`--tag` 也可写作 `--version`；`--commit` 必须是完整 40 位小写十六进制提交（会自动规范化大小写）。以下示例在 `FlClashK` 仓库根目录运行，输入/输出放在仓库外的临时目录 `../.cache/`；请按实际环境替换为受控的临时路径。

```bash
# 验证候选 CI artifact（Windows amd64）
python tool/k_release.py verify \
  --zip ../.cache/incoming/FlClashK-windows-amd64.zip \
  --commit <full-40-hex-source-commit> \
  --tag v0.9.6-k.1 \
  --platform windows-amd64

# 需要完整历史快照或从其他 checkout 读取时
python tool/k_release.py verify \
  --zip ../.cache/incoming/FlClashK-windows-amd64.zip \
  --commit <full-40-hex-source-commit> \
  --tag v0.9.6-k.1 \
  --platform windows-amd64 \
  --repo . \
  --existing-tags-file ../.cache/incoming/all-tags.txt

# 准备未签名 Windows amd64 桌面预发布资产（必须显式 opt-in）
python tool/k_release.py prepare \
  --zip ../.cache/incoming/FlClashK-windows-amd64.zip \
  --commit <full-40-hex-source-commit> \
  --tag v0.9.6-k.1 \
  --platform windows-amd64 \
  --out ../.cache/release-v0.9.6-k.1 \
  --allow-unsigned-prerelease
```

`verify` 对其他平台把 `--platform` 换成相应值（Android 用 `--platform android`），只打印核验摘要与资产摘要；`prepare` 换非 `windows-amd64` 会被拒绝。没有 `--allow-unsigned-prerelease` 时，`prepare` 拒绝输出未签名 Windows 桌面预发布，且不创建输出目录。

## 工具核查内容

1. **源提交与仓库**：`origin` 必须是 `https://github.com/kyndexx/FlClashK.git`；源提交必须存在于仓库；从源提交读取 `concord` 与 `plugins/prism_ui` 的 `160000` gitlink，并与 provenance 子模块提交逐一核对；子模块 URL 必须是项目支持的 Fork `https://github.com/kyndexx/concord-k.git` 与 `https://github.com/chen08209/prism_ui.git`。
2. **实际 `k-build.yml`（按源提交读取）**：只允许 `push`（仅 `k/stable`，无 `tags` 触发）与 `workflow_dispatch`；顶层权限仅 `contents: read`，禁止 secrets、发布动作、上游地址等；构建矩阵必须包含工具支持的标准托管 runner 与初始五行（Android、Windows amd64、Linux amd64、macOS arm64/amd64），ARM 桌面行保持在 `INCLUDE_ARM` 后；打包命令必须处理平台/架构、`--arch` 仅限 macOS、`--android-debug` 仅限 Android、`-v`、禁止 `--targets` 子集，并且**必须显式传入非空 `--tag` 值**；上传步骤必须仅上传 `./dist`、`if-no-files-found: error`，并按 `FlClashK-<platform>[-arch][-debug]` 格式命名。
   - 若工作流未在打包命令中显式传 `--tag`，工具会拒绝准备。该检查只是基于文本/结构的**启发式辅助**，既可能漏过脚本语义变化，也可能拒绝合法的格式调整；工具不修改工作流，工作流更新时需人工复核并同步维护校验规则与测试。
3. **CI artifact ZIP**：只接受根级普通文件；拒绝目录、绝对路径、`/` 或 `\`、`..`、重复/大小写冲突项、符号链接、特殊文件、加密或未知压缩方式，以及任何 `debug` 文件名。ZIP 必须恰好包含 `manifest.json`、`provenance.json`、`FlClashK-<version>-SHA256SUMS` 和该平台全部预期资产，拒绝任何额外或缺失项。
4. **manifest / provenance / checksums**：JSON 必须 UTF-8、无重复键，键集合与字段类型严格匹配；版本、提交、平台、架构、form（`setup`/`portable`/`null`）、channel（`pre`/`stable`）、校验和文件名必须一致；manifest 按名称排序且恰好列出平台预期资产；SHA256SUMS 必须与 manifest 摘要一致、逐行 `<64hex>  <name>`、排序且不夹带其他资产；每个资产实际解压字节数与 SHA-256 必须与 manifest 一致。
5. **平台与文件名**：Windows 仅 `FlClashK-<version>-windows-<arch>-setup.exe` 与 `-portable.zip`；macOS 为 `-macos-<arch>.dmg`；Linux 为 `-linux-<arch>.AppImage`、`.deb`、`.rpm`；Android 非 debug 发布资产为 `-android-arm64.apk`、`-android-armv7.apk`、`-android-amd64.apk`（provenance `target.arch` 为 `universal`，这是包工具实际写出的目标标记）。CI 的 Android 产物是 debug 包，必须拒绝且不得发布。
6. **provenance 来源与签名真实性**：`product`/`filePrefix` 为 `FlClashK`；`schemaVersion: 1`；`pubspecVersion` 基础版本与标签一致；CI 元数据仅允许仓库、ref（`refs/heads/k/stable`）、提交、工作流名（`FlClashK build`）和可选数字 run id/attempt，仓库/提交必须与输入一致；额外环境或 actor 字段直接拒绝。`buildMode` 必须为 `release`；`productionSigned` 必须为 `false`；`signing` 必须严格等于平台实际可生成值：Windows/Linux `unsigned`、macOS `ad-hoc`、Android 发布 `not-verified`。工具不验证证书，因此拒绝任何 `signed`/`productionSigned: true` 声称，不能假装已签名。
7. **脱敏输出**：`provenance.json` 只由白名单字段重建：版本、tag、channel、commit、pubspecVersion、target、buildMode、signing、productionSigned、单个发布资产、checksums、子模块 url/commit、source（repository/ref/commit/workflow）。不包含 run id/attempt、ZIP 路径、本地路径、环境变量、额外 CI 字段或未授权资产。Windows 未签名构建的 `signing: unsigned`、`productionSigned: false` 原样保留。

### 静态检查的边界与真实发布前置核验

`k-build.yml` 静态检查、ZIP 内部一致性和 provenance 字段校验都是离线辅助，只说明给定 ZIP/提交/本地标签之间没有触发工具规则，**不代表对 artifact 来源的认证或背书**，也不能证明该 ZIP 确实由 GitHub Actions 产生。真实发布前，维护者必须独立核对：

- **GitHub CI run**：在 `kyndexx/FlClashK` 上确认目标工作流（`k-build.yml` / `FlClashK build`）、事件与 ref 为 `k/stable`、`head_sha` 等于源提交、运行结论成功，并记录 `run_id`/`run_attempt`；确认候选由显式 `--tag v0.9.6-k.1` 构建，而非 nightly 或浏览器/本地构建。
- **GitHub artifact 与摘要**：从该次 run 获取对应非 debug artifact（如 `FlClashK-windows-amd64`），核对 artifact 的 `run_id`/`run_attempt`、名称、未过期状态及 GitHub 提供的 `digest`；本地下载 ZIP 的 SHA-256 必须与 GitHub artifact 摘要一致，且 ZIP 内 provenance 的 CI 字段与该次 run 一致。
- **完整远端 tags**：通过 GitHub API 分页或 `git ls-remote --tags origin` 枚举全部远端 tags，确认不存在目标标签且远端 K 标签的最大序号与本地/`--existing-tags-file` 完整快照一致；再将完整列表交给工具复核 K.N 序列。不得仅凭本地 `git tag` 或工具通过就认定标签完整。
- **人工审查与发布决定**：确认源提交、工作流改动、签名声明、资产清单与校验和均已独立复核；静态检查通过不能替代上述人工核验。

## 人工独立发布操作（仅 `kyndexx/FlClashK`）

所有发布动作由维护者人工执行，先创建 **draft**，复核并取得批准后才发布；禁止通过工作流或脚本自动发布。不要将 token、私钥、订阅、原始协议、日志或本地路径写入仓库、Release 资产或命令历史；token 仅从受控的秘密存储注入环境变量，并遵循最小权限。

1. **前置审查**：确认来源提交位于 `kyndexx/FlClashK` 的 `k/stable`，工作流符合静态检查并通过人工审查；按上节核实对应 GitHub CI run、artifact 摘要及完整远端 tags，确认 `v0.9.6-k.1` 是该仓下一个 K 序号且尚未存在。确认该工作流显式 `--tag v0.9.6-k.1` 构建，Android、其他平台、内核、服务端不在该预发布范围；运行 `verify`/`prepare`，记录命令输出摘要及三件输出文件。
2. **核对标签与提交**：如远端尚无目标标签，只在人工批准发布流程中创建或让 GitHub API 由发布操作创建；若已存在，核对其指向源提交且未被移动或复用。不要删除或重打旧标签。
3. **创建草稿 Release**：用受控的最小权限 token 调用
   `POST https://api.github.com/repos/kyndexx/FlClashK/releases`
   JSON 至少包含：
   ```json
   {
     "tag_name": "v0.9.6-k.1",
     "target_commitish": "<full-40-hex-source-commit>",
     "name": "FlClash K v0.9.6-k.1",
     "body": "Windows amd64 未签名测试预发布；仅用于验证，不代表正式签名版本。",
     "draft": true,
     "prerelease": true
   }
   ```
   确认响应的 `draft` 为 `true`、`prerelease` 为 `true`、`tag_name` 正确、`target_commitish`/标签提交等于源提交。`prerelease` 必须显式写出，不能因为标签含 `-k.1` 就省略或推断。
4. **上传三件资产**：仅上传 `prepare` 输出目录中的安装器 exe、`FlClashK-0.9.6-k.1-SHA256SUMS`、`provenance.json`。逐个调用
   `POST https://uploads.github.com/repos/kyndexx/FlClashK/releases/{release_id}/assets?name=<urlencoded-name>`
   （`Accept: application/vnd.github+json`、`Content-Type: application/octet-stream`）。上传后通过
   `GET https://api.github.com/repos/kyndexx/FlClashK/releases/{release_id}` 核对资产恰好三件、名称/大小/摘要与本地一致，且 `draft: true`、`prerelease: true`。
5. **人工复核与批准**：检查 Release 正文明确写明仅 Windows amd64、测试用途、未签名（SmartScreen 可能警告）、无正式签名/公证声明；不得包含其他平台或非公开信息；检查校验和与来源文件内容。未经人工批准不得把 `draft` 改为 `false`。
6. **发布草稿**：获得批准后调用
   `PATCH https://api.github.com/repos/kyndexx/FlClashK/releases/{release_id}`
   发送 `{"draft": false, "prerelease": true}`。`prerelease` 必须保持/显式设为 `true`，即使标签形式为 K 版本。不要改成稳定发布，不要使用 `latest` 强制标记。
7. **发布后核验**：调用 `GET /repos/kyndexx/FlClashK/releases/tags/v0.9.6-k.1`（及 release id）确认 `draft: false`、`prerelease: true`、标签提交等于源提交、资产恰好三件；重新下载校验和并核对安装器 SHA-256。若发现错误，不自动删除旧标签/旧资产/旧 Release，立即停止并上报维护者处理。
8. **禁止项**：不向 `chen08209/FlClash` 或其他上游/Fork 发布；不操作 `concord-k`、`metacubexd-k`、GHCR、staging/线上环境；不推送分支、不打标签之外的远端写操作、不运行自动发布动作。

## 签名与公证前置策略

- **Windows**：当前 CI 产物是 `signing: unsigned`、`productionSigned: false`。只能走显式 `--allow-unsigned-prerelease` + GitHub `prerelease: true` 的测试预发布，Release 正文与界面说明必须写明未签名。正式发布/稳定版前必须具备受信任的 Authenticode 代码签名证书（存放在仓库和 CI 配置之外的受控秘密/硬件介质），对安装器及需要签名的可执行文件做带可信时间戳的签名，用 `signtool verify /pa /all` 核验签名链，并更新可验证的 provenance/流程后才能移除未签名 opt-in；在此之前不得声称已签名或发布稳定版。
- **macOS**：CI 产物是 `signing: ad-hoc`、`productionSigned: false`，未做 Developer ID 签名和 Apple 公证，Gatekeeper 会拦截。正式发布前必须配置 Developer ID Application 证书、Hardened Runtime/entitlements，对 app 内二进制全部签名，使用 `notarytool` 公证并 staple，使用 `codesign`/`spctl` 核验；无证书时只允许经明确 opt-in 的桌面预发布，本工具当前仅可 `verify`，不准备或上传 macOS 资产。
- **Linux**：当前为 unsigned 包，只有校验和完整性，没有仓库/包签名；本工具当前仅可 `verify`，不准备或上传 Linux 资产。若未来发布预发布同样需要明确策略与校验和声明。
- **Android**：CI 通过 `--android-debug` 产出 debug 签名 APK（artifact 名 `FlClashK-android-debug`，文件名 `-debug.apk`，provenance `buildMode: debug`、`signing: debug-keystore`），本工具一律拒绝，绝不可发布。正式 Android 发布必须使用独立 release keystore（不入库、不放在 artifact、不放进日志/Issue），通过受控的 CI secret/Gradle 属性注入并在 CI 生成签名配置，使用 `apksigner verify` 核验；当前工具对非 debug Android 仅做结构与 `not-verified` 检查，不代表验证了 APK 签名，也不准备或上传 Android 资产。不同仓库各自维护独立的标签计数、签名与发布策略。

## 更新兼容性

- Dart 侧 `ReleaseVersion`、`isPublished`、`namesReleaseFiles` 等需支持 `vX.Y.Z-k.N`（按数字比较 K.N，跨上游版本保持递增）；构建时必须显式传 `--tag` 让 `env.json` 的 `RELEASE_TAG`/安装信息带 K 标签，否则安装器无法与 `pubspec` 的 `X.Y.Z` 区分预发布。
- 更新器按标签推导资产名：`releaseVersionOfTag("v0.9.6-k.1") == "0.9.6-k.1"`，因此安装器名、SHA256SUMS 名和 provenance 版本都必须遵循 `0.9.6-k.1`；校验和资产 `FlClashK-0.9.6-k.1-SHA256SUMS` 必须包含更新器要下载的安装器对应行。不要改名或省略校验和。
- 更新发现要求 Release 已发布（`draft: false`）；稳定通道使用 GitHub `releases/latest`（不含 prerelease），预发布通道扫描所有非草稿 Release。GitHub `prerelease: true` 会把本测试版从稳定通道排除，同时让预发布通道可见；这是独立于 K 标签的属性。`K.N` 递增保证未来版本（包括升级上游后）按数字正确排序，绝不重置。
- Windows 自动替换只适用于 Inno Setup 安装版（应用目录存在 `unins000.exe`），便携 zip 不自动替换；保留安装器名和静默更新参数（`/SILENT /SUPPRESSMSGBOXES /NORESTART /SP- /updatefrom=`）以兼容更新器。来源文件仅用于审计，不改变更新器查找逻辑。

## 测试

测试只用合成 ZIP、临时 Git 仓库与合成提交/标签，不接触真实节点、订阅、凭据、线上环境或安装器：

```bash
python test/tool/k_release_test.py
```

覆盖四平台资产验证、Windows 三件输出、未签名 opt-in、K 格式与完整标签序列（含数字比较、跨上游升级、显式历史文件与 `git tag`）、仓库/引用/提交/内核 gitlink、工作流漂移、调试包与签名伪造、ZIP 越界/符号链接/重复/未授权项、manifest/checksums/provenance 篡改和输出目录保护。测试不执行安装、上传、发布、提交、推送、打标签或网络请求。
