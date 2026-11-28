# Agent Skill × Docker × Azure Container Apps Job

Claude の **Agent Skill** を Docker イメージに同梱し、**Azure Container Apps Job**
としてサーバーレス実行するサンプルです。

タスクは 3 つ入っていて、環境変数 `TASK` で切り替えます。

| `TASK` | 内容 | 1回のコスト目安 |
|---|---|---|
| **`env-report`**（既定） | 導通確認用。スクリプトを1回実行してコンテナの health check レポートを出す | **$0.01〜0.05** |
| `code-review` | 実用サンプル。対象リポジトリを clone して差分をレビューする | $0.2〜0.6（大きい差分で $1〜2） |
| `explain-code` | 対象リポジトリを clone して差分の内容を解説する（レビューではなく説明） | $0.2〜0.6（大きい差分で $1〜2） |

まず `env-report` で「Skill が読み込まれ → エージェントループが回り → レポートが
stdout に出る」までを数セントで確認し、動いてから `code-review` / `explain-code` に
切り替える流れです。

```
┌─ Docker image ──────────────────────────────┐
│  /home/agent/.claude/skills/                │  ← Agent Skills
│      env-report/SKILL.md                    │
│      code-review/SKILL.md                   │
│      explain-code/SKILL.md                  │
│  /app/bin/collect-env.sh                    │  ← env-report が叩く唯一のコマンド
│  /app/app/run_agent.py                      │  ← Claude Agent SDK (Python)
│  claude-agent-sdk (Claude Code バイナリ同梱)  │
└─────────────────────────────────────────────┘
                    │ az acr build
                    ▼
            Azure Container Registry
                    │
                    ▼
   Azure Container Apps Job (Manual trigger)
     env: TASK / MODEL / RUN_ID / ...
     secret: ANTHROPIC_API_KEY / STORAGE_CONNECTION_STRING
                    │
                    ├─ stdout に Markdown レポート → az containerapp job logs show
                    ▼
        Blob Storage ({RUN_ID}/{MODEL}/{TASK}/report-*.md)
```

## コストについて

### Anthropic API

上の表は概算です。**実際の金額は毎回ジョブのログに出ます** — `run_agent.py` が
SDK の `ResultMessage.total_cost_usd` を拾って出力します:

```
[agent] finished: success (3 turns)
[agent] cost: $0.0213
```

`env-report` を安くしている仕組み:

- モデルは **haiku**（$1 / $5 per MTok）。`code-review` / `explain-code` は sonnet
- **ツール呼び出しは1回だけ**。Skill 側で「`collect-env.sh` を1回実行、他は何もするな」と明示し、
  許可ツールもそのパス限定にしてある
- `max_turns=6` で上限を固定。暴走しても数セントで止まる
- レポートは表 1 つ＋1 行の判定のみ

エージェントは毎ターン会話履歴を再送するため、**コストはターン数に対して
おおむね二次で効きます**。高くつくときは、まず `MAX_TURNS` を下げてください。

### Azure

- **Container Apps Job** — 従量課金。月 180,000 vCPU 秒の無料枠があり、
  このサンプルの実行はまず無料枠に収まります
- **Container Registry (Basic)** — 約 $5/月の**固定費**。ここが放置すると効いてくるので、
  試し終わったら `./infra/cleanup.sh` を実行してください
- **Log Analytics** — Container Apps Environment に付随。取り込み量ぶんだけ
- **Storage Account (Standard_LRS)** — レポートのアップロード先。従量課金で、
  このサンプルの使い方なら数円/月に収まります

## リポジトリ構成

| パス | 役割 |
|------|------|
| `.claude/skills/env-report/SKILL.md` | 導通確認用 Skill |
| `.claude/skills/code-review/SKILL.md` | コードレビュー Skill（レビュー手順・観点・出力形式） |
| `.claude/skills/explain-code/SKILL.md` | コード解説 Skill（解説手順・観点・出力形式） |
| `bin/collect-env.sh` | `env-report` が実行する唯一のスクリプト |
| `app/run_agent.py` | エントリポイント。タスク定義 → Agent SDK 実行 → レポート出力・Blob アップロード |
| `Dockerfile` | Skill を `~/.claude/skills/` に配置した実行イメージ |
| `infra/env.sh` | 各スクリプト共通の設定（`.env` があれば読み込む） |
| `infra/deploy.sh` | RG / ACR / Storage Account / Container Apps Env / Job を一括作成 |
| `infra/run-job.sh` | ジョブを 1 回実行して完了まで待つ |
| `infra/run-comparison.sh` | `explain-code` を複数モデルで並列実行し、結果を同じ RUN_ID で Blob に集約 |
| `infra/logs.sh` | 実行ログ（＝レポート）を取得 |
| `infra/cleanup.sh` | 作成したリソースをまとめて削除 |
| `scripts/run-local.sh` | Azure に出す前にローカル Docker で同じイメージを検証 |
| `api/function_app.py` | HTTP の入口（Azure Functions）。入力を検証して Job を起動する |
| `app/egress_probe.py` | 出口制限の確認用。許可/遮断されるべき宛先に接続を試す |
| `infra/network-up.sh` / `network-down.sh` | VNet + Azure Firewall（FQDN 許可リスト）の作成 / 課金部分の削除 |
| `infra/egress-test.sh` | VNet 内でプローブを実行し、出口制限の効き具合を確認 |
| `infra/net-logs.sh` | Firewall の許可・拒否ログを表示 |
| `infra/api-deploy.sh` / `api-ip.sh` / `api-call.sh` | API の作成・IP 許可リストの変更・呼び出し |

## 前提

- Anthropic API キー（`ANTHROPIC_API_KEY`）
- ローカル検証用に Docker
- デプロイ用に [Azure CLI](https://learn.microsoft.com/cli/azure/install-azure-cli) と `az login` 済みのサブスクリプション

設定はリポジトリルートの `.env` に置けます（`.gitignore` 済み）:

```sh
ANTHROPIC_API_KEY=sk-ant-...
LOCATION=japaneast
# TASK=code-review
# TARGET_REPO_URL=https://github.com/your-org/your-repo
# BASE_REF=main~3
```

## 1. ローカルで動かす

```sh
./scripts/run-local.sh
```

イメージをビルドして `env-report` を実行し、レポートを標準出力と `out/report.md` に
書き出します。出力はこんな形です:

```markdown
# Agent Container Health Check

| Check | Value |
|-------|-------|
| OS / arch | Linux x86_64 |
| Python | Python 3.12.x |
| ...
```

重いほうを試すとき:

```sh
TASK=code-review \
TARGET_REPO_URL=https://github.com/your-org/your-repo \
BASE_REF=main~3 HEAD_REF=main \
./scripts/run-local.sh
```

## 2. Azure にデプロイする

```sh
./infra/deploy.sh              # TASK=env-report で作られる
TASK=code-review ./infra/deploy.sh
```

冪等なので、コード変更後に再実行すればイメージの作り直し＋ジョブ再作成まで通しで行われます。
やっていること:

1. リソースグループを作成
2. Azure Container Registry を作成（`--admin-enabled`）
3. **`az acr build` でクラウド側ビルド** — ローカル Docker 不要、かつ確実に `linux/amd64` で焼かれる
4. Storage Account と Blob コンテナを作成（レポートのアップロード先）
5. Container Apps Environment を作成
6. Manual トリガーのジョブを作成。`ANTHROPIC_API_KEY` と Storage の接続文字列は
   Container Apps の secret として保存し、環境変数は `secretref:` 参照のみを持つ

## 3. 実行してレポートを取り出す

```sh
./infra/run-job.sh     # 起動して完了まで待つ
./infra/logs.sh        # 直近の実行ログ（＝レポート＋実コスト）を表示
```

ジョブ定義を変えずに 1 回だけ設定を変えたい場合は `OVERRIDE_ENV` を使います:

```sh
OVERRIDE_ENV="TASK=code-review TARGET_REPO_URL=https://github.com/org/repo BASE_REF=v1.0.0" \
./infra/run-job.sh
```

### モデル比較で実行する

同じ対象リポジトリ・差分範囲を `haiku` / `sonnet` / `opus` の3モデルで並列実行し、
結果をまとめて Blob Storage に保存します:

```sh
TARGET_REPO_URL=https://github.com/org/repo BASE_REF=v1.0.0 \
./infra/run-comparison.sh
```

比較するモデルは `MODELS="haiku sonnet ..."` で変更できます。実行が終わると
共有の `RUN_ID`（UTC タイムスタンプ）が表示され、各モデルのレポートは
`{RUN_ID}/{MODEL}/explain-code/report-*.md` として同じコンテナ配下に並ぶので、
`az storage blob list --prefix "${RUN_ID}/"` で一覧して見比べられます。

## 4. ネットワーク制限サンプル（入口 IP 制限 + 出口 Firewall）

AWS の「API Gateway + Lambda → ジョブ」にあたる構成を、**入口は IP 制限、出口は FQDN 許可リスト**
で閉じる形で作ったサンプルです。

| AWS | このサンプル（Azure） |
|---|---|
| API Gateway + Lambda | **Azure Functions**（Flex Consumption、HTTP トリガー） |
| Resource Policy の IP 制限 | Function App の **アクセス制限（Access Restrictions）** |
| IAM ロール（ECS RunTask 権限） | **Managed ID** + `Container Apps Jobs Operator`（この Job 1 つにスコープ） |
| ECS RunTask | Container Apps Job の **start API**（ARM） |
| SG / NACL / NAT + プロキシ | **VNet + Azure Firewall + UDR**（FQDN で許可リスト） |

なぜ出口を閉じるのか: このジョブは他人のリポジトリを clone し、LLM がコマンドを
実行できます。リポジトリ内の悪意ある文章（プロンプトインジェクション）で API キーや
ソースを外部に送らされても、**許可していない宛先には Firewall が通さない**ようにするためです。

### リソース関連図

```mermaid
flowchart LR
    client["Client<br/>許可 IP のみ"]
    arm["ARM<br/>management.azure.com<br/>Job start API"]

    subgraph rg["Resource Group: rg-agent-skill-*"]
        direction LR

        subgraph api["入口（Azure Functions）"]
            func["Function App<br/>func-explain-code-*<br/>Flex Consumption / Python 3.12<br/>POST /api/explain"]
            ar["アクセス制限<br/>許可 IP 以外は 403"]
            mi["Managed ID"]
            role["ロール割り当て<br/>Container Apps Jobs Operator<br/>スコープ = Job 1 つ"]
            ai["Application Insights"]
        end

        subgraph shared["共有リソース"]
            acr["Container Registry<br/>code-review-agent イメージ"]
            st["Storage Account<br/>reports コンテナ / Function 配備用"]
            law["Log Analytics<br/>Container Apps のログ"]
        end

        subgraph open["VNet なし（NETWORK_MODE=open）"]
            cae1["Container Apps Env<br/>cae-agent-skill-*"]
            job1["Job: job-code-review"]
        end

        subgraph vnet["VNet: vnet-agent-skill (10.0.0.0/16)"]
            direction TB
            subgraph snet["snet-aca (10.0.0.0/23)<br/>delegated: Microsoft.App/environments"]
                cae2["Container Apps Env<br/>cae-agent-skill-vnet-*<br/>Workload profiles"]
                job2["Job: job-code-review-vnet"]
                probe["Job: job-egress-probe"]
            end
            rt["Route Table: rt-agent-skill<br/>0.0.0.0/0 → Firewall"]
            subgraph fwsn["AzureFirewallSubnet (10.0.2.0/26)"]
                fw["Azure Firewall<br/>fw-agent-skill"]
            end
            policy["Firewall Policy<br/>fwp-agent-skill<br/>FQDN 許可リスト"]
            pip["Public IP"]
            fwlaw["Log Analytics<br/>log-fw-agent-skill-*"]
        end
    end

    anthropic["api.anthropic.com"]
    github["github.com"]
    other["example.com など<br/>許可リスト外"]

    client -->|"HTTPS + function key"| ar --> func
    func --- mi
    mi -.->|"認証"| role
    func -->|"Job を起動"| arm
    arm --> job1
    arm --> job2
    func -.-> ai

    cae1 --- job1
    cae2 --- job2
    cae2 --- probe
    job1 -.->|"image pull"| acr
    job2 -.->|"image pull"| acr
    job1 -->|"レポート保存"| st
    job2 -->|"レポート保存"| st
    cae1 -.-> law
    cae2 -.-> law

    snet -->|"UDR"| rt --> fw
    policy -.->|"適用"| fw
    fw --- pip
    fw -.->|"診断ログ"| fwlaw
    fw ==>|"許可"| anthropic
    fw ==>|"許可"| github
    fw -.->|"許可（ACR / Storage / MCR）"| st
    fw --x|"拒否"| other
```

- **実線**がリクエストの流れ、**点線**が参照・ログ・権限です。
- `NETWORK_MODE=open` のジョブは Firewall を通らず、制限なしでインターネットに出ます。
  `NETWORK_MODE=vnet` のジョブだけが Firewall 経由になります。両者は同じ RG・ACR・Storage を共用します。
- Function がどちらのジョブを起動するかは、`api-deploy.sh` を実行したときの `NETWORK_MODE` で決まります。

### リクエストの流れ

```mermaid
sequenceDiagram
    autonumber
    participant C as Client
    participant F as Function App
    participant M as Managed ID
    participant A as ARM
    participant J as Job (VNet 内)
    participant W as Azure Firewall
    participant X as 外部

    C->>F: POST /api/explain + function key
    Note over F: 許可 IP 以外はここで 403<br/>（コードは実行されない）
    F->>F: 入力検証（GitHub URL / ref の形式）→ 不正なら 400
    F->>M: アクセストークンを要求
    M-->>F: ARM 用トークン
    F->>A: Job start（TASK=explain-code 固定）
    A-->>F: 202 + 実行名
    F-->>C: 202 + 実行名
    A->>J: 実行開始
    J->>W: api.anthropic.com / github.com
    W->>X: 許可リストにあれば通す
    J->>W: example.com
    W--xJ: 拒否（Firewall ログに Deny）
    J->>J: 解説レポートを Blob に保存
```

### 手順

```sh
# --- 出口制限（VNet + Firewall） ---------------------------------------
./infra/network-up.sh                  # VNet / Firewall / 許可リスト / UDR / 診断ログ（数分かかる）
NETWORK_MODE=vnet ./infra/deploy.sh    # VNet 内の環境とジョブを作る
./infra/egress-test.sh                 # 通る宛先と遮断される宛先を確認（モデルは呼ばない）
./infra/net-logs.sh                    # Firewall の Allow / Deny ログ（反映に 5〜10 分）
./infra/network-down.sh                # 終わったら必ず実行（Firewall は時間課金）

# --- 入口制限（Functions + IP 制限） -----------------------------------
./infra/deploy.sh                      # VNet なしのジョブ（Function の接続先）
./infra/api-deploy.sh <あなたのIP>      # Function 作成・権限付与・デプロイ・IP 制限
./infra/api-call.sh https://github.com/<owner>/<repo> [base_ref] [head_ref]
./infra/api-ip.sh <別のIP>              # 許可 IP を変更（自分以外にすると 403 を確認できる）
```

`api-call.sh` の引数は `repo_url`（必須）、`base_ref`（既定 `HEAD~1`）、`head_ref`（既定 `HEAD`）です。
`repo_url` は `https://github.com/<owner>/<repo>` の形のみ受け付け、ref は先頭が `-` のものを拒否します
（git のオプションとして解釈されるのを防ぐため）。呼ぶと `explain-code` が実際に走るので、
**1 回 $0.2〜0.6 かかります**（大きい差分は $1〜2）。

`NETWORK_MODE=vnet` を付けないと、VNet なしのジョブ（`job-code-review`）が対象になります。
`./infra/run-job.sh` や `./infra/logs.sh` も同様です。

### Firewall の許可リスト（`network-up.sh` が作るもの）

| ルール | 種類 | 宛先 | 用途 |
|---|---|---|---|
| `claude-api` | FQDN（HTTPS） | `api.anthropic.com` | Claude API |
| `target-repo` | FQDN | `github.com` | 解説対象の clone |
| `report-storage` | FQDN | `<storage>.blob.core.windows.net` | レポート保存 |
| `image-pull` | FQDN | ACR 本体とデータエンドポイント、`mcr.microsoft.com`、`*.data.mcr.microsoft.com` | イメージ取得 |
| `acr-layer-storage` | FQDN | `*.blob.core.windows.net` | ACR のレイヤー配信（後述の穴） |
| `aca-platform` | ネットワーク（サービスタグ） | MicrosoftContainerRegistry / AzureFrontDoor.FirstParty / AzureActiveDirectory / AzureMonitor / AzureContainerRegistry の 443 | Container Apps の動作に必要 |

Azure Firewall は**許可リスト以外を既定で拒否**します。ルールを追加したいときは `network-up.sh` に足してください
（ポータルで直接足したルールは、`network-down.sh` でポリシーごと消えます）。

### ポータルでの確認場所

- **許可 IP**: Function App → ネットワーク → 受信トラフィック → アクセス制限
  （メインサイトと Kudu サイトの 2 タブ。`api-ip.sh` は両方に同じ内容を入れる）
- **Firewall の許可ルール**: Firewall ポリシー `fwp-agent-skill` → ルール コレクション
  （`allow-app-fqdn` と `allow-platform-tags`）
- **経路**: ルート テーブル `rt-agent-skill` → ルート（`default-via-firewall`）と、関連付けられたサブネット
- **許可・拒否ログ**: Log Analytics `log-fw-agent-skill-*` の `AZFWApplicationRule` / `AZFWNetworkRule`

### 確認できたこと / まだ確認していないこと

| 項目 | 状態 |
|---|---|
| VNet 内のジョブが Firewall 越しに Claude API と通信できる | 確認済み（`env-report` が成功） |
| 許可リスト外（example.com / httpbin.org）が Firewall に拒否される | 確認済み（`egress-test.sh` と Firewall ログ） |
| Function App の IP 制限が効く | 確認済み |
| Function から `explain-code` ジョブを起動できる | 確認済み（VNet なしのジョブ） |
| **Function → VNet 内ジョブ → Firewall の通し** | **未確認**（Function の接続先は VNet なしのジョブだった） |

### 学んだこと・ハマりどころ

- **VNet は既存の Container Apps 環境に後から付けられない。** UDR で出口を制御するには
  **Workload profiles 環境**が必要。このサンプルは既存環境に触れず、別の環境を並べて作る。
- **NSG は FQDN を指定できない**ので、出口を `api.anthropic.com` だけに絞る用途には Azure Firewall を使う。
- **Firewall の許可リストは「動かして Deny ログから洗い出す」作業になる。**
  最初は ACR のレイヤー配信が通らずジョブ作成が失敗した（EOF）。
  `net-logs.sh` で `jpemanaged*.blob.core.windows.net` が Deny されているのを見て原因が分かる。
- **穴: `*.blob.core.windows.net` を許可している。** ACR のレイヤーは Azure 管理の共有 Storage から配信され、
  ホスト名が固定されないための暫定対応。**他人の Storage アカウントへの書き出しも通る**ので、完全な出口制限ではない。
  塞ぐには ACR Premium（専用データエンドポイント / Private Link）が必要で、費用が上がる。
- **Container Apps の基盤が約 10 分おきに `*.azurecontainerapps.dev` / `*.azurecontainerapps.io` へ通信し、Deny されている。**
  ジョブの動作には影響しなかったので許可していない（何の通信か未検証）。
- **Job の起動は ARM（management.azure.com）への呼び出しで、VNet の外を通る。**
  Function の入口制限と、ジョブの出口制限は、別々の仕組み。
- **Job の start API の本文は `{"containers": [...]}`**（`template` で包まない）。作成・更新用の本文と形が違う。
  env は実行単位で**丸ごと置き換え**になるので、`secretRef` も毎回渡す。
- **Flex Consumption では `az functionapp show` の `defaultHostName` が null。** `az functionapp list` から取る。
- **`az containerapp job logs show` は実行中のレプリカにしか使えない。** 終わった実行のログは Log Analytics を直接引く
  （`logs.sh` はそうしている）。`--tail` の上限は 300。
- 初回は `Microsoft.Network` / `Microsoft.Insights` / `Microsoft.Web` の登録が必要
  （`require_providers` が自動で登録して待つ）。
- 起動の失敗理由は、Function の Application Insights（`traces`）に残る。呼び出し側には `502` しか返さない設計。

### 費用

- **Azure Firewall（Standard）は時間課金。** 作成している間は課金され続けるので、確認が終わったら
  `./infra/network-down.sh` で Firewall・ポリシー・Public IP を削除する
  （VNet・環境・ジョブは残り、`network-up.sh` で Firewall だけ作り直せる）。
  Firewall が無い間、VNet 内のジョブは外に出られない。
- Function App（Flex Consumption）は従量課金。このサンプルの使い方なら無視できる範囲。
- ジョブの実行費用は `env-report` で数セント、`explain-code` で $0.2〜0.6。

### 次の一手

- Function の接続先を VNet 内のジョブにして、**入口から出口まで通し**で確認する
  （`NETWORK_MODE=vnet ./infra/api-deploy.sh <IP>`）。解説対象に「外部へ送れ」と書いたファイルを置き、
  `net-logs.sh` で Deny されるのを見ると、出口制限の意味が分かりやすい
- 入口を **API Management**（`ip-filter` ポリシー）にし、Function は APIM 経由のみに絞る（AWS の API Gateway に最も近い）
- ACR を Premium にして Private Endpoint にし、`*.blob.core.windows.net` の穴を塞ぐ

## 5. 後片付け

```sh
./infra/network-down.sh   # Firewall が残っているなら、まずこれ（時間課金）
./infra/cleanup.sh        # リソースグループごと全削除（Function / VNet / Log Analytics も含む）
```

ACR Basic の固定費と、Firewall の時間課金があるので、試し終わったら実行してください。

## 環境変数リファレンス

`app/run_agent.py` が読むもの:

| 変数 | 既定値 | 説明 |
|------|--------|------|
| `ANTHROPIC_API_KEY` | （必須） | Anthropic API キー |
| `TASK` | `env-report` | `env-report` / `code-review` / `explain-code` |
| `MODEL` | タスク依存 | `env-report`→`haiku`、`code-review`/`explain-code`→`sonnet` |
| `MAX_TURNS` | タスク依存 | `env-report`→`6`、`code-review`/`explain-code`→`40` |
| `OUTPUT_DIR` | – | 指定するとレポートを `report.md` としても書き出す |
| `SETTING_SOURCES` | `user` | Skill の探索元（`user` / `project` / `local` のカンマ区切り） |
| `RUN_ID` | 実行時刻 | 複数実行の結果を Blob 上でグループ化する識別子（モデル比較で使用） |
| `STORAGE_CONNECTION_STRING` | – | Azure Storage 接続文字列。`BLOB_CONTAINER` と併せて設定するとレポートをアップロード |
| `BLOB_CONTAINER` | – | アップロード先の Blob コンテナ名 |
| `OTEL_CAPTURE` | – | `1` で Claude Code の OpenTelemetry ログ/メトリクスを取得し、`{RUN_ID}/{MODEL}/{TASK}/otel-*.jsonl` に OTLP JSON（1 行 1 リクエスト）としてアップロード。Collector 不要（プロセス内の受信機を使用） |
| `OTEL_LOG_USER_PROMPTS` | – | `1` でイベントにプロンプト本文も含める（機密情報が Blob に残る点に注意） |

`code-review` / `explain-code` のみ:

| 変数 | 既定値 | 説明 |
|------|--------|------|
| `TARGET_REPO_URL` | – | clone 対象。未設定なら `WORKSPACE_DIR` を既存リポジトリとして扱う |
| `GIT_TOKEN` | – | プライベートリポジトリ用。https URL に注入される |
| `BASE_REF` | `origin/HEAD` | 差分の基点。解決できなければ `origin/HEAD` → `HEAD~1` の順にフォールバック |
| `HEAD_REF` | `HEAD` | 差分の先端 |
| `CLONE_DEPTH` | `50` | shallow clone の深さ。`0` で全履歴 |
| `REVIEW_PROMPT` | – | プロンプトに追記する追加指示 |
| `WORKSPACE_DIR` | `/workspace/repo` | リポジトリの配置先 |

## 設計上のポイント

**Skill はユーザースコープに置く。** SDK が Skill を見つけるのは `setting_sources`
が指すファイルシステム上の場所です。`project` スコープ（`<cwd>/.claude/skills/`）は
`code-review` では cwd＝clone したリポジトリになるため、対象リポジトリに `.claude/` が
あると**その中身がエージェントへの指示として読み込まれてしまいます**。そのため
Dockerfile では Skill を `/home/agent/.claude/skills/` に配置し、既定の
`SETTING_SOURCES` を `user` のみにしています。

**権限はプリアプルーブ方式。** TTY のないコンテナで許可プロンプトが出るとジョブが
タイムアウトまでハングします。`permission_mode="dontAsk"` にして、許可リストに
無いツールはプロンプトではなく拒否させています。許可範囲はタスクごとに最小化:

- `env-report` — `Skill` と `Bash(bash /app/bin/collect-env.sh)`（このパスの完全一致のみ）
- `code-review` / `explain-code` — `Skill` / `Read` / `Grep` / `Glob` と `Bash(git:*)`（bash は git サブコマンドのみ）

**標準出力＝レポート、標準エラー＝進捗。** 進捗ログを stderr に分けているので、
ローカルでは `docker run ... > report.md` がそのまま使えます。

**イメージは大きい（約 700MB）。** `claude-agent-sdk` の wheel が
プラットフォーム固有の Claude Code バイナリ（約 290MB）を同梱するためです。
アーキテクチャ違いの wheel はビルド時ではなく**実行時**に失敗するので、
`--platform linux/amd64` の指定を外さないでください。

## 拡張の方向性

- **Skill を増やす** — `.claude/skills/<name>/SKILL.md` を追加し、
  `run_agent.py` の `TASKS` に 1 エントリ足す（skill 名・許可ツール・モデル・ターン上限）
- **モデル比較結果の評価** — `run-comparison.sh` は Blob にレポートを集約するところまで。
  次の一手は、`RUN_ID` 配下のレポートをまとめて読み、LLM-as-judge やルーブリックで
  スコアリングして1枚の比較レポートにする集計スクリプト
- **定期実行** — `--trigger-type Schedule --cron-expression "0 9 * * 1"` でジョブを作る
- **イベント駆動** — `--trigger-type Event` で Storage Queue / Service Bus をトリガーにし、
  GitHub Webhook から PR ごとにレビューを起こす
- **認証の本番化** — ACR の admin ユーザーをやめてマネージド ID＋AcrPull ロールにし、
  API キーは Key Vault + `keyvaultref:` で参照する

## 参考

- [Claude Agent SDK — Python reference](https://code.claude.com/docs/en/agent-sdk/python)
- [Agent Skills in the SDK](https://code.claude.com/docs/en/agent-sdk/skills)
- [Azure Container Apps Jobs](https://learn.microsoft.com/azure/container-apps/jobs)
- [Anthropic API pricing](https://platform.claude.com/docs/en/about-claude/pricing)
