# 呼びかけによる自動ウェイク

「音声入力」に続けて話すと一度だけ録音が始まり、通常の会話では始まらない。

## Sub-features

- W0、W1 は単独語の検出と本文だけの陰性対照。
- W2 は呼びかけだけで待機後に取り消す場合。
- W3〜W5 は一息、短い間、明確な間。W6、W7 は類似音と文中の言及。

## How to get to it (user POV)

メニューバーで待ち受け中にマイクに向かって話す。呼びかけ前にキー操作はしない。

## Driving it with verify.sh

Preconditions: SKILL.md の Doctor が成功。リポジトリ直下で
`sh .claude/skills/verify-wake-merge/verify.sh` を実行する。
W0 は「音声入力」でマーカーが一つ、W1 は「明日の会議の資料を作って」で発火しない。
次の台本は自動検証も読み取る。実機に持ち込む場合に限り、以下で合成音声を別途生成できる。

```sh
export VS_VERIFY_ROOT=$(mktemp -d /tmp/vs-live.XXXXXXXX)
V=.claude/skills/verify-voice-switch-mac/verify.sh
$V say W1 "明日の会議の資料を作って"
$V say W2 "音声入力 [[slnc 5000]]"
$V say W3 "音声入力明日の会議の資料を作って [[slnc 2000]]"
$V say W4 "音声入力 [[slnc 150]] 明日の会議の資料を作って [[slnc 2000]]"
$V say W5 "音声入力 [[slnc 1000]] 明日の会議の資料を作って [[slnc 2000]]"
$V say W6 "温泉に行く予定を立てて [[slnc 2000]]"
$V say W7 "今日は音声入力の設定を調べた [[slnc 2000]]"
```

- W2 は待機が一度、続いて dictation cancelled、出力なし。
- W3〜W5 は dictation started（early を含む）と phase: recording が各一度。待機を経なくてもよい。
- W6、W7 は音声認識の記録があり、待機・録音・出力はすべてゼロ。

## Gotchas

W0 のコマンド発火は本文付き起動の証明には使えない。無音指定なしでも合成器が
間を作る場合がある。波形で実際の間隔を確認する。切り出し位置 cut at は録音開始時刻とは異なる。
