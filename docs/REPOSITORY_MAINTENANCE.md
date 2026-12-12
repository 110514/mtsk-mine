# 仓库维护

## 本机官方模型配置

官方构建的维护者可在 `Config/OfficialSpeech.local.xcconfig` 设置 `MTSK_OFFICIAL_SPEECH_CONFIG_URL`。使用 Xcode 的可选 include，文件已加入 Git 忽略规则。XCConfig 会把连续的两个斜杠解析为注释，配置示例如下。

```xcconfig
MTSK_URL_SLASH = /
MTSK_OFFICIAL_SPEECH_CONFIG_URL = https:$(MTSK_URL_SLASH)$(MTSK_URL_SLASH)speech.example/config
```

请将真实配置保存在本机并限制文件访问。公开源码构建可以省略这个文件。构建会将配置值写入应用包的 Info.plist，需要公开分发的构建应按要公开的服务地址配置。

## main 合并

[`main-owner.json`](../.github/rulesets/main-owner.json) 只允许仓库所有者 `cloudmantou` 通过 Pull Request 更新 `main`。[`main-audit.json`](../.github/rulesets/main-audit.json) 另行要求 PR、`CODEOWNERS` 指定的仓库所有者批准、最新的主分支和成功的 `local-audit/owner` 状态，并阻止强推与删除。两套规则共同生效。

1. 在本机检出 PR，获取最新 `origin/main`，阅读改动并运行适用测试。
2. 确认当前检出的提交与 GitHub PR 的最新提交一致，且包含当前远端 `main`。PR 代码或基线变更后重新审计。
3. 由维护者使用自己的 GitHub 凭据为这个提交登记审计状态，批准对应 PR 后合并。

```sh
(
  set -e
  printf 'PR 编号 '
  read -r pr_number
  test -z "$(git status --porcelain)"
  git fetch https://github.com/cloudmantou/mtsk-open-source.git refs/heads/main
  audit_head=$(git rev-parse HEAD)
  remote_head=$(gh pr view "$pr_number" --repo cloudmantou/mtsk-open-source \
    --json headRefOid,baseRefName,state,isDraft \
    --jq 'select(.baseRefName == "main" and .state == "OPEN" and .isDraft == false) | .headRefOid')
  test "$(gh api user --jq .login)" = cloudmantou
  test "$audit_head" = "$remote_head"
  git merge-base --is-ancestor FETCH_HEAD "$audit_head"
  printf '本地已审计提交 %s，输入该提交完整 SHA 确认登记 ' "$audit_head"
  read -r confirmed
  test "$confirmed" = "$audit_head"
  gh api --method POST "repos/cloudmantou/mtsk-open-source/statuses/$audit_head" \
    -f state=success -f context=local-audit/owner -f description='Maintainer completed local code audit'
)
```

GitHub 禁止批准自己创建的 PR。需要进入 `main` 的改动应由贡献者账号开 PR，由仓库所有者在本地审计后批准。GitHub 可以执行所有者审批与检查门槛，本地审计由所有者本人确认。
