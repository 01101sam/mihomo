#!/usr/bin/env bash
# gh-real.sh 的测试替身：状态全放在 $AP_FAKE_DIR 下的文件里，接口见 gh-real.sh 开头。
# 只能被 source。

: "${AP_FAKE_DIR:?AP_FAKE_DIR must point to the fake state directory}"

# 最近一次“发布”的 record（由测试用 fake_publish 写入）。
# 这个函数在 ap-sync.sh 取完远端、推送之前被调用，AP_FAKE_HOOK 借此在这个窗口里模拟别人同时推送。
ap_gh_last_record() {
  [[ -z ${AP_FAKE_HOOK:-} ]] || eval "$AP_FAKE_HOOK"
  local f=$AP_FAKE_DIR/record-$1.json
  [[ -f $f ]] && cat "$f"
  return 0
}

ap_gh_release_tags() {
  [[ -f $AP_FAKE_DIR/tags.txt ]] && cat "$AP_FAKE_DIR/tags.txt"
  return 0
}

# AP_FAKE_ISSUES_DISABLED 非空：模拟 fork 关闭了 Issues，所有 issue 操作失败
issues_enabled() {
  [[ -z ${AP_FAKE_ISSUES_DISABLED:-} ]] || {
    echo "the repository has disabled issues" >&2
    return 1
  }
}

ap_gh_issue_find() {
  issues_enabled || return 1
  local d
  for d in "$AP_FAKE_DIR"/issue/*/; do
    [[ -d $d ]] || continue
    if [[ $(<"$d/channel") == "$1" && $(<"$d/state") == open ]]; then
      basename "$d"
    fi
  done
  return 0
}

ap_gh_issue_open() {
  issues_enabled || return 1
  local n d
  mkdir -p "$AP_FAKE_DIR/issue"
  n=$(($(find "$AP_FAKE_DIR/issue" -mindepth 1 -maxdepth 1 -type d | wc -l) + 1))
  d=$AP_FAKE_DIR/issue/$n
  mkdir "$d"
  printf '%s' "$1" >"$d/channel"
  printf '%s' "$2" >"$d/title"
  printf 'open' >"$d/state"
  cp "$3" "$d/body"
  : >"$d/comments"
  echo "$n"
}

ap_gh_issue_comment() {
  cat "$2" >>"$AP_FAKE_DIR/issue/$1/comments"
}

ap_gh_issue_close() {
  printf 'closed' >"$AP_FAKE_DIR/issue/$1/state"
  printf '%s' "$2" >"$AP_FAKE_DIR/issue/$1/close-comment"
}
