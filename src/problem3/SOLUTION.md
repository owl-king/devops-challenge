# Debugging report

## Problems found

### Infrastructure

- `default.conf` forwards to `api:3001`, but the API listens at `3000`.
- `depends_on` starts services in order but does not wait for Postgres or Redis to be ready.
- `init.sql` is not mounted, so its Postgres configuration is not applied.
- Services have no health checks or restart policies.
- Postgres data is lost when its container is recreated.

### Application code

- `/status` always returns `200`, even when Postgres or Redis is down.
- `db.release()` only runs after a successful query. Query errors can leak connections and exhaust the pool.
- Postgres and Redis calls have no explicit failure limits, so requests may hang or retry for too long.

## Diagnosis

- Compared the port in `nginx/conf.d/default.conf` with `app.listen()` in `api/src/index.js`.
- Ran `docker compose config` to check dependencies, mounts, and environment variables.
- Traced the error path after `pool.connect()` and found the missing release.
- Reviewed `/status` and confirmed that it does not check dependencies.

## Fixes applied

### Infrastructure

- Changed the Nginx upstream to `api:3000`, added proxy timeouts, and exposed `/status` through Nginx.
- Added health checks for Postgres, Redis, and the API. Services now wait for healthy dependencies.
- Added restart policies and a persistent Postgres volume.
- Mounted `init.sql` so the Postgres configuration is applied.

### Application code

- Updated `/status` to check Postgres and Redis and return `503` when unavailable.
- Replaced `pool.connect()` with `pool.query()` to prevent connection leaks.
- Added PostgreSQL connection/query timeouts and Redis connection/retry limits.
- Added dependency error logging and return `503` without exposing internal errors.

## Monitoring and alerts

- Alert on high latency, `5xx` responses, failed health checks, and container restarts.
- Monitor PostgreSQL connections/query latency and Redis latency/memory/evictions.
- Add external checks for `/status` and `/api/users` through Nginx.

## Production prevention

- Test the complete Nginx-to-API route in CI with Docker Compose.
- Use separate liveness and dependency-aware readiness checks.
- Test Postgres and Redis failures and confirm the API returns `503` and recovers.
- Set connection-pool sizes, timeouts, and retry limits using load-test results.
- Validate health checks, mounts, volumes, and dependency conditions with `docker compose config` in CI.
- Use gradual deployments with health-based rollback.
- Run multiple API instances and regularly test database backup restoration.

## Additional suggestions

- Commit `package-lock.json` and use `npm ci` for reproducible builds.
- Run the API container as a non-root user.
- Mount the Nginx configuration as read-only.
- Add graceful shutdown so the API closes database and Redis connections before exiting.
- Scan application dependencies and container images for vulnerabilities in CI.
- Use managed secrets instead of credentials stored in configuration.
- Pin application dependencies to tested versions and container images to immutable digests.
- Add CPU/memory limits and container log rotation.
- Add Nginx rate limiting and security headers.
- Send application logs and metrics to a centralized monitoring system.
- Increase PostgreSQL `max_connections` only after capacity testing.
