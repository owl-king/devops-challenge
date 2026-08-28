# Problem 5 — Fortify the Castle

The scope is still spot trading. Custody, deposits, withdrawals, KYC, futures, and
margin are not included. Adding them would need a new security review.

## 1. Security priorities

I would protect these areas in this order:

1. AWS accounts, networks, data, and deployments.
2. Service isolation, logs, alerts, and recovery.
3. Trading availability and safe infrastructure changes.
4. Balances, orders, and trades.
5. User accounts, sessions, and private data.

A short delay in public price data is acceptable. An exposed database, wrong order,
or unexplained balance is not.

## 2. Updated architecture, with security changes marked

- **[ADDED]**: new in this design.
- **[CHANGED]**: existed in Problem 1, but now has stronger security.
- **[KEPT — RISK ACCEPTED]**: existed in Problem 1 and stays unchanged because the
  remaining risk is acceptable.

![Infrastructure](assets/aws_architecture_updated.png)

Infrastructure security is part of every system path:

- **Public path [CHANGED]**
  - CloudFront, WAF, TLS, and rate limits protect the ALB.
  - The S3 website bucket is private.

- **Service path [CHANGED]**
  - Tasks run in private subnets with small security groups.
  - Each service has its own IAM role.

- **Data path [CHANGED]**
  - DynamoDB, MSK, Valkey, and backups use encryption.
  - Only approved services can reach each data store.

- **Event path [CHANGED]**
  - MSK uses TLS, service identity checks, and topic rules.
  - Matching and settlement have no normal Internet access.

- **Audit path [ADDED]**
  - Logs leave the production account.
  - Production workers cannot change old logs.

- **Deployment path [ADDED]**
  - CI uses short-term AWS access.
  - Production runs scanned and signed images.

## 3. Why each infrastructure change is there, and what it protects against

### Edge and network

- **[CHANGED] Protect the public edge**
  - Use TLS 1.2 or later and HSTS.
  - Put CloudFront and AWS WAF before the ALB.
  - Use WAF rules for common attacks and large requests.
  - Set different limits for login, orders, reads, and WebSockets.
  - Use Shield Standard for basic DDoS protection.
  - This blocks simple attacks before they reach private services.

- **[CHANGED] Keep workloads private**
  - Only the ALB stays in public subnets.
  - ECS tasks, MSK, NATS, and Valkey have no public IPs.
  - Security groups allow only required connections.
  - VPC flow logs record allowed and blocked traffic.
  - This reduces direct attacks and movement between services.

- **[ADDED] Control outbound traffic**
  - Use private VPC endpoints for AWS services.
  - Matching and settlement have no normal Internet access.
  - Other services use a small list of approved destinations.
  - Log DNS requests and new outbound destinations.
  - This makes data theft and remote control harder after an attack.

### AWS access and service isolation

- **[ADDED] Separate AWS accounts**
  - Use separate accounts for production, test, CI, security, and logs.
  - Block public storage and unencrypted resources with organization rules.
  - Block changes that turn off important security logs.
  - This limits the damage from a stolen account.

- **[CHANGED] Give each service small permissions**
  - Each ECS service gets its own IAM role.
  - The API can write orders, reservations, and outbox events.
  - Matching can read orders and write fills.
  - Settlement can read fills and update the ledger.
  - Projectors can read events and update market views.
  - NATS and Valkey cannot change balances or orders.
  - This stops one broken service from controlling the full system.

- **[CHANGED] Protect service traffic**
  - Use TLS between services.
  - Use MSK identity checks and topic rules.
  - Give NATS services and clients different access details.
  - Change certificates and service secrets on a schedule.
  - A private IP address alone does not make a request trusted.

### Containers

- **[CHANGED] Limit each container**
  - Run it as a non-root user.
  - Use a read-only file system where possible.
  - Remove unused operating-system permissions.
  - Set CPU and memory limits.
  - Keep ECS Exec off by default.
  - Allow emergency access only with MFA, approval, expiry, and logs.
  - This reduces damage if a container is taken over.

### Data, keys, and secrets

- **[CHANGED] Encrypt stored data**
  - Encrypt DynamoDB, MSK, S3, backups, and logs with KMS.
  - Use different keys for production, test, logs, and backups.
  - Give each service access only to the keys it needs.
  - Alert on unusual key use.
  - This protects stolen disks and backups.

- **[CHANGED] Store secrets safely**
  - Keep secrets in Secrets Manager.
  - Do not store them in code or local environment files.
  - Give each service access only to its own secrets.
  - Change secrets when the service supports it.
  - Never print secrets or tokens in logs.

- **[KEPT — RISK ACCEPTED] Keep DynamoDB as the source of truth**
  - DynamoDB stores orders, balances, and ledger records.
  - MSK stores ordered events for replay.
  - Valkey stores only temporary data.
  - A lost cache may make the system slower, but it cannot change balances.

### Logs and alerts

- **[ADDED] Keep audit logs outside production**
  - Send CloudTrail and service logs to a separate log account.
  - Store them in versioned S3 with Object Lock.
  - Production roles cannot delete or edit old logs.
  - Remove tokens, secrets, and unneeded private data from logs.
  - This gives trusted evidence after an incident.

- **[ADDED] Detect unusual activity**
  - Use GuardDuty for unusual AWS and network activity.
  - Use Security Hub to collect important findings.
  - Use AWS Config to find unsafe cloud changes.
  - Send serious alerts to the on-call engineer.
  - Prepare response steps for stolen accounts, data leaks, wrong orders, ledger
    errors, and DDoS attacks.

### Build and deployment

- **[ADDED] Protect the build process**
  - CI uses short-term OIDC access to AWS.
  - Do not store long-term AWS keys in CI.
  - Scan code, secrets, packages, containers, and infrastructure files.
  - Create a software list, called an SBOM, for every release.
  - Sign container images.
  - This reduces unsafe code, stolen keys, and changed images.

- **[CHANGED] Protect production releases**
  - Require approval for production.
  - Deploy the exact signed image, not a changing `latest` tag.
  - Release to a small group first.
  - Roll back when errors or delays increase.
  - Record who approved and deployed each release.

### Availability and recovery

- **[CHANGED] Protect trading capacity**
  - Keep the three-AZ design from Problem 1.
  - Keep separate capacity for orders and settlement.
  - Slow public market data before private trading.
  - Limit queues and use timeouts and backpressure.
  - Test one-AZ loss and 500 reconnects per second.

- **[CHANGED] Test recovery**
  - Use DynamoDB point-in-time recovery.
  - Keep encrypted backups in another AWS account.
  - Use MSK replay and S3 file versions.
  - Test a full restore and ledger check every quarter.
  - A backup is not trusted until a restore test passes.

- **Failure rules**
  - Keep order and settlement capacity separate from public market data.
  - Reduce public traffic before private trading traffic.
  - Store logs for a short time if the log system is down, then retry and alert.
  - Roll back an infrastructure or application release when health checks fail.
  - Prefer a controlled stop over running on damaged infrastructure.

## 4. What I would refuse to ship without

- Private workloads with no public task IPs.
- Small security groups and IAM roles.
- Separate production and log accounts.
- TLS, safe secret storage, and encryption at rest.
- Locked CloudTrail and audit logs.
- Scanned and signed releases.
- MFA and separate accounts for admins.
- Tests for one-AZ loss, traffic floods, and failed services.
- A successful backup restore test.
- Security response steps and an on-call owner.
- An independent infrastructure security test before launch.

## 5. What I deliberately left out, and the trade-offs I accepted

- **No service mesh at first**
  - Current protection: TLS, IAM roles, MSK rules, NATS rules, and security groups.
  - Accepted risk: service rules and traffic reports are less consistent.
  - Revisit when the number of services grows.

- **No AWS Network Firewall at first**
  - Current protection: private endpoints, small destination lists, and traffic logs.
  - Accepted risk: less detailed checks of outbound traffic.
  - Revisit when more third-party services are added.

- **No active-active trading across Regions**
  - Current protection: three AZs, remote backups, and a tested recovery Region.
  - Accepted risk: a full Region failure may stop trading for hours.
  - Reason: two active matchers for one symbol could split the order book.

- **No Shield Advanced at first**
  - Current protection: Shield Standard, CloudFront, WAF, limits, and scaling.
  - Accepted risk: less AWS help and cost cover during a large DDoS attack.
  - Revisit when downtime costs more than the service.

- **No extra encryption for every order field**
  - Current protection: KMS, small IAM roles, and limited private data.
  - Accepted risk: approved services can read normal order fields.
  - Revisit if the data review finds highly private or regulated fields.

- **No direct SIEM call during an order**
  - Current protection: the order stores user and event IDs. Audit export is retried.
  - Accepted risk: an alert may be delayed for a short time.
  - Reason: the SIEM must not control the 100 ms order path.

## 6. Missing facts and assumptions

- **Countries and laws**
  - Assumption: this is a spot exchange without custody in this scope.
  - Need: exact countries, licences, user types, and legal duties.
  - How: meet legal and compliance teams before launch.

- **Data list**
  - Assumption: orders, balances, user IDs, IPs, and admin events are private.
  - Need: every data field, its location, owner, and purpose.
  - How: scan the system and interview data owners.

- **Data storage time**
  - Assumption: financial and security records stay longer than normal logs.
  - Need: exact storage and deletion periods.
  - How: legal and privacy teams approve a data-retention list.

- **Recovery goals**
  - Assumption: almost no ledger data can be lost in one Region. A Region failure may
    need several hours of recovery.
  - Need: agreed recovery time and data-loss limits.
  - How: run a business impact review and test the agreed goals.

- **Real traffic and attacker size**
  - Assumption: use Problem 1's 500 HTTP RPS, 10,000 WebSockets, 100,000 messages per
    second, and 500 reconnects per second.
  - Need: user locations, launch traffic, and likely attack size.
  - How: use load tests, WAF logs, launch plans, and DDoS exercises.

## 7. Additional application changes:

### Login and sessions **[ADDED]**

- Use a managed OIDC login service.
- Use Authorization Code flow with PKCE.
- Prefer passkeys or security keys for MFA.
- Treat account recovery and MFA reset as high-risk actions.
- Keep access tokens in browser memory for 5–10 minutes.
- Keep refresh tokens in secure, HTTP-only cookies.
- Change the refresh token after every use.
- Close all related sessions if an old refresh token is used again.
- Never put tokens in URLs or logs.

### Access checks **[CHANGED]**

- Check access for every private API call and WebSocket subject.
- Get the account ID from the checked token, not from the browser request.
- Check the token source, target service, signature, expiry, and allowed action.
- Test that one user cannot read, create, or cancel another user's orders.

### Input and order safety **[CHANGED]**

- Allow only known fields, symbols, prices, sizes, and number formats.
- Use whole-number units for money, not floating-point numbers.
- Set order count, cancel, price, size, and total-value limits.
- Reject old requests outside a short time window.
- Tie each retry key to one user and one exact request.
- Give every order and event a unique ID.

### Safe order flow **[CHANGED]**

1. WAF blocks common attacks and heavy traffic.
2. The API checks the token with a recent trusted public key.
3. The API checks the account, request, limits, and available funds.
4. One DynamoDB transaction reserves funds and saves the order and outbox event.
5. The API returns `202 Accepted` only after the transaction is saved.
6. Matching and settlement continue in the background.
7. Settlement applies each fill once.
8. Ledger entries must balance to zero and cannot make available funds negative.
9. A regular check compares orders, fills, balances, and ledger entries.

Token checks happen inside the API, so the login service is not part of the 100 ms
order path. If access, funds, or ledger state cannot be checked, the order fails.

### Browser and WebSocket safety **[CHANGED]**

- Use strict browser rules to limit scripts and allowed websites.
- Block other sites from placing the trading page inside a frame.
- Do not put secrets in browser code.
- Do not load ads or unknown tracking tools on trading pages.
- Check the user when opening a WebSocket.
- Give each connection short-term NATS access.
- Allow only public or that user's private subjects.
- Do not allow browsers to publish internal messages.
- Limit connections, subjects, message size, and slow clients.

### Application failure rules

- Stop an order when identity, access, balance, or ledger state is unclear.
- Stop affected trading after a serious ledger mismatch.
- Do not depend on the login service or SIEM inside the 100 ms order path.
- Prefer a controlled trading stop over accepting unsafe orders.

### Application controls I would refuse to ship without

- Tests that prove one user cannot access another user's account.
- MFA and safe session handling.
- Strict input and trading-limit checks.
- Safe fund reservation and duplicate-order protection.
- Ledger balance checks and regular comparison of orders, fills, and balances.
- An independent application security test before using real funds or private data.

### Application risk kept as it stands

- Public market data stays open without login.
- Caching, rate limits, and connection limits reduce abuse.
- Automated collection of public data is an accepted risk.
- Revisit this choice if data licences or market rules change.
