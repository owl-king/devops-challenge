# Problem 1 — Building Castle in the Cloud

## 1. Selected spot-trading features at [Binance Spot Trading](https://www.binance.com/en/trade/USDC_USDT?type=spot)

![Annotated spot-trading features](assets/spot_features.png)

| UI component | What it does |
|---|---|
| SPA | Loads the trading page in the browser. |
| Market summary | Shows price, 24-hour change, high, low, and volume. |
| Watchlist | Shows price updates for many trading pairs. |
| Realtime order book | Shows current bids and asks. |
| Chart data | Shows historical and live OHLCV candles. |
| Order entry | Places or cancels limit and market orders. |
| Recent trades | Shows public trades for the selected pair. |
| Order history | Shows the user's open orders, past orders, and fills. |

OUT OF SCOPE: **Futures, margin, staking, bots, fiat payments, KYC, crypto custody, and on-chain deposit/withdrawal processing, detailed API implementation, auth, CICD system** 

## 2. Workload assumptions

- 500 RPS is the sustained peak HTTP traffic at the AWS edge.
- The 500 RPS includes REST calls and WebSocket connections/reconnections.
- Live order-book, ticker, candle, and trade updates use NATS over WebSocket.
- The initial load is 10,000 concurrent WebSockets and 100,000 outbound messages/second.
- A reconnect storm may reach 500 new WebSockets/second for five minutes.
- All synchronous HTTP endpoints must stay below 100 ms at p99.
- `POST /orders` returns `202 Accepted` only after the order and fund reservation are
  durable. Matching continues asynchronously.
- Market-data freshness targets are 250 ms for book/trades and 2 seconds for candles.

### Workload used in this design

| HTTP request type | RPS | Examples |
|---|---:|---|
| Public reads | 180 | Summary, watchlist, chart, book snapshot |
| Trading writes | 125 | Place and cancel orders |
| Private reads | 75 | Open orders, history, balances |
| Auth and metadata | 70 | Login, token refresh, trading rules |
| WebSocket connect/reconnect | 50 | Initial connection or reconnect |
| **Total** | **500** | Sustained peak |

## 3. Components behind the UI

| Component | Role |
|---|---|
| Trading API | Handles authentication, order validation, fund reservation, and private queries. |
| Matching workers | Keep ordered books by symbol and match orders using price-time priority. |
| Settlement workers | Apply fills and update orders, balances, and ledger entries. |
| Market-data projectors | Build summaries, watchlists, candles, book views, and recent trades. |
| NATS WebSocket cluster | Sends live market updates to browsers and handles reconnecting or slow clients. |

## 4. AWS architecture

![AWS architecture diagram](assets/aws_architecture.png)

### Order flow

1. The client sends `POST /orders` with an idempotency key.
2. The Trading API authenticates and validates the request.
3. One DynamoDB transaction reserves funds and writes the order and outbox record.
4. The API returns `202 Accepted`. This path must stay below 100 ms at p99.
5. DynamoDB Streams publishes the command to an MSK partition keyed by symbol.
6. One matching worker processes that symbol in order and emits fills.
7. Settlement updates the ledger and balances with an idempotent transaction.
8. Projectors update Valkey and publish live data through NATS WebSocket subjects.

## 5. Why these AWS services?

| Choice | Why | Alternative |
|---|---|---|
| S3 + CloudFront | Cheap and fast SPA hosting. Static files do not use API capacity. | Amplify Hosting is easier but adds little here. |
| ALB | Supports TLS, HTTP routing, health checks, and WebSocket upgrade. | NLB is faster at Layer 4 but does not provide HTTP routing. |
| ECS Fargate | Simple operations for APIs, workers, and NATS. No server management. | Lambda is not ideal for busy workers or long-lived connections. EKS is too complex for 500 RPS. |
| DynamoDB | Fast key access, ACID transactions, conditional writes, Streams, PITR, and automatic multi-AZ copies. | Aurora is easier for SQL reports but adds a writer and connection pool to the order path. |
| Amazon MSK | Durable ordered log, replay, partitions, and consumer groups. | Kinesis is simpler, but stable symbol ownership is harder during shard changes. SQS FIFO is not a full event log. |
| [NATS](https://docs.nats.io/) | Efficient WebSocket pub/sub for live book, trade, ticker, and candle updates. | A custom WebSocket service needs more code. API Gateway WebSocket charges per connection/message and does not provide NATS subjects. |
| ElastiCache for Valkey | Fast market-data snapshots and rate counters. It can be rebuilt. | DAX only caches DynamoDB access. In-process caches differ between tasks. |
| KMS + Secrets Manager | KMS manages encryption keys for DynamoDB, MSK, S3 audit data, and application data. Secrets Manager stores NATS credentials and application signing secrets. | AWS-managed keys cost less. Plain environment variables are simpler but unsafe for credentials. |
| CloudWatch + X-Ray | Managed logs, metrics, tracing, and alarms. | Prometheus/Grafana are useful later but need more operations. |

## 6. Availability and the 100 ms target

- Run the system across three Availability Zones.
- Start with six API tasks: two per AZ. Test each task at 200 RPS below 60% CPU.
- Run at least three NATS nodes and three matching hosts across the AZs.
- Run MSK with three brokers and replication factor 3.
- Use DynamoDB on-demand capacity at first.
- Scale APIs by CPU and ALB requests per target.
- Scale NATS by connections, messages, bytes, slow consumers, and CPU.
- Scale workers by MSK consumer lag.

Example p99 budget for `POST /orders`:

| Part | Budget |
|---|---:|
| TLS and ALB | 15 ms |
| Authentication and validation | 15 ms |
| DynamoDB transaction | 35 ms |
| Application work | 10 ms |
| Jitter reserve | 25 ms |
| **Total target** | **100 ms** |

## 7. Cost estimation

This rough estimate assumes:

- `us-east-1` and 730 hours/month;
- 30% average HTTP usage compared with the 500 RPS peak;
- 100,000 WebSocket messages/second at 250 compressed bytes each;
- no tax or AWS support-plan cost.

| Item | Estimated specification | Monthly estimate |
|---|---|---:|
| ECS Fargate (ARM) | 6 API tasks at 0.5 vCPU/1 GB; 3 NATS and 3 matching tasks at 1 vCPU/2 GB; 3 settlement and 3 projector tasks at 0.5 vCPU/1 GB. Total: 18 tasks, 12 vCPU, 24 GB. | $350 |
| Amazon MSK | 3 `kafka.t3.small` brokers across 3 AZs, 100 GB storage per broker. | $120–200 |
| DynamoDB on-demand | About 75 reads/s and 40 trading writes/s on average; 1 KB items, transactional writes, Streams, and PITR. | $400–900 |
| ElastiCache for Valkey | 1 `cache.t4g.small` primary and 2 replicas across 3 AZs. | $70–150 |
| ALB and VPC networking | 1 ALB across 3 AZs, about 10,000 active WebSockets and 25 MB/s processed data. | $450–700 |
| S3 and CloudFront | 10 GB SPA assets, 500 GB audit/snapshot storage, and 1 TB static-content delivery. | $50–150 |
| CloudWatch and X-Ray | About 200 GB logs/month, custom metrics, alarms, and sampled traces. | $100–300 |
| KMS and Secrets Manager | 3 customer-managed KMS keys and about 5 NATS/application secrets, including API operations. | $5–15 |
| Internet data transfer | 100,000 messages/s × 250 bytes × 30 days = about 65 TB/month. | $5,300–6,500 |
| **Estimated total** | **Without tax and AWS support plan.** | **$6,850–9,300/month** |

## 8. Scaling plan

### Current: 500 RPS

- One Region and three AZs.
- Coarse ECS services.
- DynamoDB on-demand.
- Three MSK brokers, three NATS nodes, and 32 symbol partitions.
- Test 500 RPS during one-AZ loss and 1,000 RPS in normal operation.

### Growth: 5,000–50,000 RPS

- Add ECS Fargate tasks for stateless APIs and workers. Scale by requests per target,
  CPU, p99 latency, and MSK consumer lag.
- Move stable, always-on workloads such as matching and NATS to ECS capacity providers
  backed by Graviton EC2. Keep Fargate for API bursts and simpler operations.
- Split Trading API, risk, account, market data, and reporting when they need different
  scaling rules.
- Add MSK brokers and partitions. Separate order, execution, and public market-data
  streams so market fan-out cannot slow order processing.
- Add NATS nodes and regional fan-out layers. Coalesce updates before sending them to
  clients.
- Change predictable DynamoDB tables to provisioned capacity with auto scaling.

### Later: multi-Region

- Keep one matching leader for each symbol. Never accept orders for the same symbol in
  two Regions at once.
- Replicate MSK events, S3 audit data, and selected DynamoDB tables.
- Serve public market data from the nearest Region.
