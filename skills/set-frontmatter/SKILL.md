---
name: set-frontmatter
description: >
  ChatLog Markdownファイルにフロントマターを一括付加・上書きする。
  /set-frontmatter で呼び出す。
  AIが会話内容を解析してtitle/type/category/topics/tagsを生成。
  .config/chatlog-exporter/dics/ の辞書を参照してcategory/topics/tagsを選定する。
argument-hint: "<input-path> [output-path] | [agent] [YYYY-MM] [--model <model>] [--concurrency <n>] [--dics <dir>] [--prompts <dir>] [--cache-dir <dir>] [--config <file>] [--debug] [--dry-run] [--no-review]"
allowed-tools: Bash, Glob
---

# set-frontmatter スキル

`chatlogs/normalizeLogs/<agent>/` 配下の ChatLog Markdown に、AI が生成したフロントマターを並列付加・上書きする。
`.config/chatlog-exporter/dics/` の辞書ファイルを参照して category / topics / tags を選定する。

## 前提条件

- `claude` コマンドが PATH に存在すること (Claude Code CLI インストール済み)
- `deno` コマンドが利用可能であること (TypeScript 実行用)
- `.config/chatlog-exporter/dics/` に辞書ファイルが存在すること

## 引数の処理

`$ARGUMENTS` を解析し、以下のルールで引数を処理:

- 引数なし → デフォルト agent の全期間を処理。
  デフォルト agent は `config.yaml` の `agent` で決まる。
  優先順位は **CLI 引数 > `config.yaml` > 組み込み既定 (`claude`)**。
  既定を変えるには `.config/chatlog-exporter/config.yaml` の `agent:` を編集する
- `<path>` → 1つのパス指定: `--input-dir` として使用 (出力はデフォルト `outputLogs`)
- `<input-path> <output-path>` → 2つのパス指定: 1つ目=`--input-dir`、2つ目=`--output-dir`
- `agent` のみ → 指定 agent・全年月
- `agent YYYY-MM` → 指定 agent・指定年月
- `--dry-run` → 書き込まず、AI 呼び出しもスキップして状態のみ確認 (後述の注意を参照)
- `--no-review` → AI によるレビューフェーズ(Phase 3.1)をスキップする
- `--input-dir <dir>` / `--output-dir <dir>` → パス指定と同じ。フラグと値をそのまま転送する
- `--model <model>` → AI モデル名 (`--model` フラグとしてそのまま転送)
- `--concurrency <n>` → 並列実行数 (`--concurrency` フラグとしてそのまま転送、デフォルト: 4)
- `--dics <dir>` / `--prompts <dir>` / `--cache-dir <dir>` → 辞書・プロンプト・キャッシュのディレクトリ (そのまま転送)
- `--config <file>` → GlobalConfig ファイルのパス (そのまま転送)
- `--debug` / `--no-debug` / `--review` → そのまま転送

> 値を取るオプションは、直後の引数を値として一緒に転送する。
> 対象は `--input-dir` / `--output-dir` / `--model` / `--concurrency` / `--dics` /
> `--prompts` / `--cache-dir` / `--config`。
> 値が `/` を含んでもパス指定 (位置引数) として扱わない。
> 一覧にない `--` オプションも解釈・削除せずそのまま転送し、判定はスクリプトに委ねる
> (未知のオプションはスクリプトが `UnknownOption` エラーにする)。
>
> 注意: `project` を引数として指定することはできない。
> プロジェクト名の位置引数は存在せず、渡すと `UnknownPositional` エラーで異常終了する。
> プロジェクト単位で処理したい場合は、そのディレクトリを `--input-dir` に渡す。

位置引数の判定ルール (インデックス固定パターン):

- パターン A: 1つ目がスラッシュを含むパス → 入力ディレクトリ (`--input-dir` 相当)。
  2つ目のパスは出力ディレクトリ (`--output-dir` 相当)
- パターン B: 1つ目が既知のエージェント (`claude`, `chatgpt`, `codex`) → AGENT。
  2つ目がある場合は `YYYY-MM` 形式が **必須** (違反すると `InvalidPeriodPosition` エラー)
- 上記いずれにも当てはまらない 1つ目の引数 → `UnknownPositional` エラー

> `YYYY-MM` を単独の位置引数として渡すことはできない。期間だけを指定する場合は agent と併記する。

例:

<!-- textlint-disable ja-technical-writing/sentence-length -->

- `/set-frontmatter chatlogs/normalizeLogs/claude/2026/2026-04` → input=そのパス、output=デフォルト
- `/set-frontmatter chatlogs/normalizeLogs/claude/2026/2026-04 chatlogs/outputLogs/claude/2026-04` → input=1つ目、output=2つ目
- `/set-frontmatter claude 2026-03` → claude/2026/2026-03
- `/set-frontmatter chatgpt 2026-03` → chatgpt/2026/2026-03
- `/set-frontmatter claude --dry-run` → claude 全年月 (dry-run)
- `/set-frontmatter claude --no-review` → claude 全年月 (レビューフェーズをスキップ)
- `/set-frontmatter claude 2026-03 --model haiku --concurrency 8` → claude/2026/2026-03 を haiku・並列 8 で処理

<!-- textlint-enable ja-technical-writing/sentence-length -->

## ステップ1: スクリプトパスの解決

Glob ツールで `**/skills/set-frontmatter/SKILL.md` を検索し、そのディレクトリを `SKILL_DIR` として確定する。

```bash
SKILL_DIR   = <set-frontmatter/SKILL.md が存在するディレクトリの絶対パス>
SCRIPT_PATH = $SKILL_DIR/scripts/set-frontmatter.ts
```

ユーザーが `--dics` を指定しない限り、`--dics` を補って渡さない。スクリプトは `config.yaml` の `dicsDir` (既定 `dics`、`.config/chatlog-exporter/` 相対) を自動解決する。

## ステップ2: 引数解析と対象ディレクトリ決定

```bash
AGENT=""         # 未指定なら渡さない（スクリプトが config.yaml の agent を解決する）
YEAR_MONTH=""
INPUT_DIR=""
OUTPUT_DIR=""
PATH_ARGS=()
OPTION_ARGS=()   # スクリプトへそのまま転送する -- オプション (値を含む)

# $ARGUMENTS を先頭から順に解析:
# 1. 値を取るオプション (--input-dir / --output-dir / --model / --concurrency /
#    --dics / --prompts / --cache-dir / --config) → フラグと直後の値を OPTION_ARGS に追加
#    (値は PATH_ARGS / AGENT / YYYY-MM の判定に使わない)
# 2. それ以外の -- で始まる引数 (--dry-run / --no-review / --review / --debug / --no-debug 等)
#    → OPTION_ARGS に追加
# 3. 残りの各引数の \ を / に正規化する
# 4. 正規化後に / を含む → PATH_ARGS に追加
# 5. それ以外は AGENT / YYYY-MM として分類

# パス引数の数で分岐:
# PATH_ARGS が1つ: INPUT_DIR=PATH_ARGS[0]
# PATH_ARGS が2つ: INPUT_DIR=PATH_ARGS[0]、OUTPUT_DIR=PATH_ARGS[1]
# PATH_ARGS が0: AGENT / YEAR_MONTH をそのまま位置引数として渡す（スクリプトが解決する）
```

`--input-dir` を指定しない場合、入力ディレクトリはスクリプト側で次のように解決される。
なお `chatlogsDir` は `config.yaml` の値で、既定は `./chatlogs`。git は使用しない。

```bash
<chatlogsDir>/normalizeLogs/<agent>[/<YYYY>/<YYYY-MM>]
```

プロジェクト名はパスに含まれない。`INPUT_DIR` 配下の Markdown はスクリプトが再帰走査するため、
ディレクトリ列挙・ループは不要。

### 出力先の決定

`--output-dir` 未指定時の既定は `<chatlogsDir>/outputLogs` になる。

> 重要: 入力パスが `.../normalizeLogs/<YYYY>/<YYYY-MM>` 形式に一致する場合、
> 出力先は入力パスの `normalizeLogs` を `outputLogs` に置換したパスに **自動的に上書きされ**、
> `--output-dir` の指定は無視される。標準的な `chatlogs/normalizeLogs/...` を入力にする限り、
> 出力は常に対応する `chatlogs/outputLogs/...` になる。

## ステップ3: スクリプト実行

```bash
# INPUT_DIR のみ指定 (OUTPUT_DIR は --output-dir を省略してスクリプトのデフォルトに委ねる):
deno run --config ./deno.jsonc --allow-read --allow-run --allow-write --allow-env --allow-net "$SCRIPT_PATH" \
  --input-dir "$INPUT_DIR" \
  "${OPTION_ARGS[@]}"

# INPUT_DIR と OUTPUT_DIR 両方指定:
deno run --config ./deno.jsonc --allow-read --allow-run --allow-write --allow-env --allow-net "$SCRIPT_PATH" \
  --input-dir "$INPUT_DIR" \
  --output-dir "$OUTPUT_DIR" \
  "${OPTION_ARGS[@]}"

# パス指定なし (AGENT / YEAR_MONTH は指定されたものだけを位置引数で渡す):
deno run --config ./deno.jsonc --allow-read --allow-run --allow-write --allow-env --allow-net "$SCRIPT_PATH" \
  $AGENT $YEAR_MONTH \
  "${OPTION_ARGS[@]}"
```

`OPTION_ARGS` はユーザーが指定した順序・値のまま渡す。Claude が独自にオプションを追加・削除・変更しない。

### 引数からオプションを組み立てる例

- `claude 2026-03` → `deno run ... "$SCRIPT_PATH" claude 2026-03`
- `claude 2026-03 --model haiku` → `deno run ... "$SCRIPT_PATH" claude 2026-03 --model haiku`
- `claude --concurrency 8 --no-review` → `deno run ... "$SCRIPT_PATH" claude --concurrency 8 --no-review`
- `chatlogs/normalizeLogs/claude/2026/2026-04 --dics ./my-dics --debug` →
  `deno run ... "$SCRIPT_PATH" --input-dir chatlogs/normalizeLogs/claude/2026/2026-04 --dics ./my-dics --debug`
- `--config ./my-config.yaml --cache-dir ./cache --dry-run` →
  `deno run ... "$SCRIPT_PATH" --config ./my-config.yaml --cache-dir ./cache --dry-run`

> `--config ./deno.jsonc` は **Deno の設定ファイル指定** であり、下記オプション表の `--config FILE`
> (GlobalConfig ファイル) とは別物。カレントディレクトリの `deno.jsonc` は、その配下にない
> モジュールの bare specifier には適用されない。User スコープに導入したスキルがこれに当たる。

INPUT_DIR 配下の Markdown はスクリプトが再帰的に走査するため、ディレクトリを列挙してループ実行する必要はない。
パス指定なしの場合、入力ディレクトリは AGENT / YEAR_MONTH からスクリプトが解決する (YEAR_MONTH 未指定なら全年月)。

## ステップ4: 結果報告

スクリプト完了後、`stderr` のサマリー行を読んでユーザーに結果を通知する。

サマリーは **stderr** に `::info::` プレフィックス付きで、次のように出力する。

```bash
::info:: 完了: total=10 success=2 fail=0 skip=0 cached=8 target=2
```

### 各カウンタの意味

| カウンタ  | 意味                                                                        |
| --------- | --------------------------------------------------------------------------- |
| `total`   | INPUT_DIR 配下で見つかった `.md` の総数                                     |
| `success` | **今回の実行で** outputDir へ書き込みに成功した件数                         |
| `fail`    | 今回の実行で失敗した件数 (AI エラー・書き込みエラー・yaml 空)               |
| `skip`    | 今回の実行でスキップした件数 (主に `--dry-run`)                             |
| `cached`  | **実行開始時点で既に書き込み済み** だったため、今回処理対象から外された件数 |
| `target`  | 今回の書き込み候補件数 (おおむね `total - cached`)                          |

> [!NOTE]
> `cached` は「今回書き込んだ件数」ではない。今回書き込んだのは `success` 。
> 初回実行で全件を書き込んだ場合は `success=677 cached=0` となり、
> 2 回目以降の再実行で全件スキップされれば `success=0 cached=677 target=0` となる。

通知形式:

- 上記 6つのカウンタ (total / success / fail / skip / cached / target) を報告する
- dry-run モードの場合はその旨を明示する

dry-run 時は追加でステータス別のファイル一覧 (`[<status>] <filename>`) を出力する。
あわせて次の集計行を出力する。

`dry-run 集計: empty=… type-category=… frontmatter=… reviewed=… written=… review-failed=… (total=…)`

この集計行の `written=` はキャッシュの **status 名** (処理の到達段階) であり、
サマリー行の `cached` と同じ値を指すがカウンタ名としては別物。

## dry-run の挙動に関する注意

`--dry-run` は「書き込まない」だけでなく、**AI 呼び出しをすべてスキップする**。

- type / category の判定、title 生成、レビューのいずれも実行されない
- キャッシュへの書き込みも行われないため、進捗は保存されない
- 対象ファイルは `success` ではなく `skip` に計上される

生成されるフロントマターのプレビュー用途には使えず、処理状態の確認モードとして扱う。

## 生成されるフロントマター構造

書き込まれるフィールドは以下に固定される (この順序で出力される):

```yaml
---
title: <AI生成>
date: <既存値を保持>
type: <AI判定: execution|incident|discussion|research|writing>
category: <辞書から選択>
session_id: <既存値を保持>
project: <既存値を保持>
slug: <既存値を保持>
topics:
  - <辞書から選択>
tags:
  - <辞書から選択>
---
```

> 注意: `summary` はフロントマターには書き込まれない。
> 上記以外のキーは書き出し時に除去される。

## 辞書ファイル

`config.yaml` の `dicsDir` (既定 `dics`、`.config/chatlog-exporter/` 相対) 配下から読み込む。
形式はいずれも **YAML** (キーが選択肢、値に `def` / `desc` / `rules` を持つ)。

- `category.dic`: category 選択肢
- `topics.dic`: topics 選択肢
- `tags.dic`: tags 選択肢 (キーが `<namespace>/<value>` 形式)
- `types.dic`: type 選択肢 (`execution` / `incident` / `discussion` / `research` / `writing`)

辞書ファイルが存在しない場合は警告を出して空として扱う。

ただし、辞書の読み込み直後に出力契約の値域を検査する。次のいずれかに当てはまると、
AI を呼び出す前に実行全体を中断する。`--dry-run` / `--no-review` の有無や AI バックエンドの種類にかかわらず中断する。

- `category.dic` が存在しない・空、またはフォールバック値 `development` を含まない
- `types.dic` が存在しない・空、またはフォールバック値 `research` を含まない

中断時は `Invalid Format: <辞書ディレクトリ>/category.dic: category: 値域が空です` のように、
原因となった辞書ファイルを示すエラーが出る。`tags.dic` / `topics.dic` は存在しない・空でも処理を続ける。

## 旧形式プロンプトテンプレートの警告

`meta.yaml` / `review.yaml` の辞書由来プレースホルダは `system` 節で描画する。
対象は `${topic_list}` / `${tags_list}` 等で、目的はプロンプトキャッシュを効かせることにある。`setup-chatlogs` は既存の
`.config/chatlog-exporter/` を上書きしない。そのため、スキルだけ更新した環境には、これらを `user` 節に置く旧形式が残りうる。

旧形式でも処理は失敗しないが、キャッシュが効かず遅いまま動く。そのため起動時に次の警告を出す。

```text
プロンプトテンプレート "meta" は旧形式です: user 節に ${topic_list}, ${tags_list} が残っており、プロンプトキャッシュが効きません。...
```

警告が出たら `/setup-chatlogs --force` でテンプレートを更新するよう案内する。
`--force` は `.config/chatlog-exporter/` 全体を上書きするため、辞書やプロンプトのローカル編集は事前に退避する。

## AI バックエンドの設定

AI バックエンドは `model` で選ぶ。指定は `--model` が `config.yaml` の `model` より優先される。

- `llama/<model>` (例: `llama/avalon`) → LAN 上の llama サーバへ HTTP で要求する。
  接続先は `config.yaml` の `llamaEndpoint` (例: `http://avalon:8080/`) で指定する。
  環境変数・CLI フラグでは指定できない
- `llamaEndpoint` が空 (既定) のまま `llama/<model>` を指定すると、`InvalidEndpoint` で中断する
- それ以外 (例: `haiku`) → 従来どおりバックエンド CLI を起動する

```yaml
model: "llama/avalon"
llamaEndpoint: "http://avalon:8080/"
```

`agent` はエクスポート元エージェント (どのログを読むか) の指定で、AI バックエンドとは別軸になる。
`agent: codex` と `model: llama/avalon` のように、両者は独立して組み合わせられる。

## 利用可能なオプション一覧

| オプション         | 説明                                                                                                               |
| ------------------ | ------------------------------------------------------------------------------------------------------------------ |
| `--input-dir DIR`  | 入力ディレクトリ (agent / period を無視)                                                                           |
| `--output-dir DIR` | 出力先 (`normalizeLogs` 入力時は自動上書きされる。上記参照)                                                        |
| `--dics DIR`       | 辞書ディレクトリ                                                                                                   |
| `--prompts DIR`    | プロンプトディレクトリ                                                                                             |
| `--concurrency N`  | 並列実行数 (デフォルト: 4)                                                                                         |
| `--cache-dir DIR`  | キャッシュディレクトリ                                                                                             |
| `--model MODEL`    | AI モデル名 (デフォルト: GlobalConfig の `model`)                                                                  |
| `--debug`          | AI 診断ログ (応答本文の一部を含む) を stderr に出力する。`config.yaml` の `debug` より優先 (`--no-debug` で無効化) |
| `--config FILE`    | GlobalConfig ファイルのパス                                                                                        |
| `--review`         | レビューフェーズを実行する (`--no-review` で無効化)                                                                |
| `--dry-run`        | 書き込まない (AI 呼び出しもスキップされる)                                                                         |

> ディレクトリを取る値 (`--input-dir` / `--output-dir` / `--dics` / `--prompts`) は
> **スラッシュを含む必要がある** (`dics` は不可、`./dics` は可)。
> 上記以外の `--` オプションを渡すと `UnknownOption` エラーで異常終了する。

## 関連スキル

基本ワークフロー:

```text
export-chatlogs → filter-chatlogs → normalize-chatlogs
  → filter-chatlogs (2 回目) → classify-chatlogs → set-frontmatter
```

- `/export-chatlogs` — ChatLog のエクスポート
- `/filter-chatlogs` — 低価値 ChatLog のフィルタリング
- `/normalize-chatlogs` — トピック別セグメントへの分割
- `/classify-chatlogs` — プロジェクト別サブディレクトリへの分類 (set-frontmatter の前工程)
