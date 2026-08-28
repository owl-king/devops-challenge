# Problem 2: Diagnose Me Doctor — Focused Proposal

## Scope

- This VM runs one application service: NGINX.
- I check NGINX first because it is the most likely source of growth.
- I check Ubuntu journals, crash dumps, and temporary files next.
- I search the whole filesystem only when the focused checks find nothing.

## Troubleshooting flow

![Troubleshooting flow](assets/troubleshooting_flow.png)

## Step 1: Check NGINX and the user impact

**Goal:** Find out whether the full disk is already affecting production traffic.

**Commands:**

```bash
systemctl status nginx --no-pager
curl -sS -o /dev/null -w '%{http_code}\n' http://127.0.0.1/
journalctl -u nginx --since "30 minutes ago" --no-pager | tail -n 100
```

**What I check:**

- Is NGINX active?
- Does the local request return the expected status?
- Are `500`, `502`, `503`, or `504` errors increasing?
- Is latency increasing?
- Is disk usage still growing quickly?

**Action:**

- If another NGINX VM is available, move traffic away from this VM.
- If this is the only router, keep NGINX running.
- Avoid a restart until the VM has safe free space.

## Step 2: Confirm what is full

**Goal:** Check whether the problem is disk blocks, inodes, or filesystem size.

**Commands:**

```bash
df -hT
df -i
lsblk -f
findmnt
```

**What I check:**

| Result | Meaning | Next action |
|---|---|---|
| `Use%` is near 100% | The filesystem has almost no free disk blocks | Continue to Step 3 |
| `IUse%` is near 100% | The filesystem has too many files | Follow Cause A |
| Disk is 64 GB but the filesystem is smaller | The partition or filesystem was not expanded | Follow Cause C |
| Filesystem is read-only | There may be an I/O or filesystem error | Follow Cause D |

- An **inode** is a filesystem record used by every file.
- When all inodes are used, the VM cannot create new files.
- This can happen even when some disk space is still free.

## Step 3: Check how NGINX uses disk

**Goal:** Check every normal reason that NGINX writes data to disk.

NGINX mainly uses disk for these three use cases:

| Use case | Data written | Common location |
|---|---|---|
| Request logging | Access and error logs | `/var/log/nginx/` or paths in `access_log` and `error_log` |
| Request and response buffering | Large uploads and large upstream responses | Paths in `client_body_temp_path` and `proxy_temp_path` |
| Response caching | Cached proxy, FastCGI, uWSGI, or SCGI responses | Paths in `proxy_cache_path` and related cache directives |

- Use `nginx -T` to read explicit settings in the active configuration.
- Use `nginx -V` to check compile-time default temporary paths.
- Do not assume that NGINX uses the common default locations.

### Use case 1: Request logging

**Commands:**

```bash
sudo nginx -T 2>&1 | grep -E 'access_log|error_log'
sudo du -sh /var/log/nginx/* 2>/dev/null
sudo logrotate -d /etc/logrotate.d/nginx
```

- If the log directory is not `/var/log/nginx`, run `du` against the path from
  `nginx -T`.

**Root-cause signals:**

- `access.log` or `error.log` is very large or growing quickly.
- Traffic, bots, or health checks create a high log rate.
- An unhealthy upstream repeats the same error many times.
- The error level is `info` or `debug`.
- Log rotation is missing or failing.

**Impact:**

- NGINX may lose access and error logs.
- Requests that need disk writes may fail.
- Ubuntu operations may report “No space left on device.”

**Recovery:**

- Save a small log sample.
- Stop the traffic or error pattern creating the logs.
- Rotate the logs:

```bash
sudo nginx -t
sudo logrotate -f /etc/logrotate.d/nginx
```

- The normal NGINX `postrotate` action reopens the logs.
- After a manual rotation, run `sudo nginx -s reopen`.
- Confirm that new entries go to the new log.
- Confirm that disk usage falls.
- Add size-based rotation, compression, short retention, and off-host logging.

### Use case 2: Request and response buffering

**Commands:**

```bash
sudo nginx -T 2>&1 | grep -E \
  'client_body_buffer_size|client_body_temp_path|client_body_in_file_only|client_max_body_size|proxy_buffering|proxy_buffers|proxy_max_temp_file_size|proxy_temp_path'
sudo nginx -V 2>&1 | tr ' ' '\n' | grep -E -- \
  '--http-(client-body|proxy|fastcgi|uwsgi|scgi)-temp-path='
```

- Check every temporary path returned by the commands:

```bash
sudo du -xhd1 TEMP_PATH_FROM_NGINX_CONFIG 2>/dev/null | sort -h
```

**Root-cause signals:**

- Many large uploads exceed `client_body_buffer_size`.
- Slow clients keep uploads open.
- Large upstream responses do not fit in the proxy memory buffers.
- Slow clients or unhealthy upstreams keep response files active.
- `client_body_in_file_only on` leaves request files on disk.

**Impact:**

- Uploads may fail.
- Proxied responses may fail or be incomplete.
- Client retries may make disk growth faster.

**Recovery:**

- Stop unusual upload or response traffic.
- Fix slow or unhealthy upstream services.
- Drain the VM before cleaning active paths.
- Remove only confirmed old temporary files.
- Keep the NGINX directories and their permissions.
- Add suitable body-size, buffer, file-size, and timeout limits.

### Use case 3: Response caching

**Commands:**

```bash
sudo nginx -T 2>&1 | grep -E \
  'proxy_cache_path|fastcgi_cache_path|uwsgi_cache_path|scgi_cache_path'
```

- Check every cache path returned by the command:

```bash
sudo du -xhd1 CACHE_PATH_FROM_NGINX_CONFIG 2>/dev/null | sort -h
```

- If there is no cache-path directive, caching is not configured.
- In that case, continue to Step 4.

**Root-cause signals:**

- `max_size` is missing or too high.
- Cached responses are larger or more numerous than expected.
- The `inactive` time is too long.
- The cache shares the root filesystem without a separate limit.

**Impact:**

- Cache data competes with Ubuntu for free space.
- NGINX may fail to cache responses.
- NGINX may fail to create temporary files.

**Recovery:**

- Drain the VM or stop cache writes.
- Remove only confirmed disposable cache files.
- Add safe `max_size`, `inactive`, and `min_free` values.
- Run `nginx -t`, then reload NGINX.
- Consider a separate bounded filesystem for a large cache.

## Step 4: Check deleted files that are still open

**Command:**

```bash
sudo lsof +L1
```

**What I expect:**

- A large file is marked as deleted.
- NGINX or another process still holds the file open.
- An active log may have been deleted instead of rotated.

**Impact:**

- The filename is gone, but its disk blocks remain allocated.
- The process can continue writing to the file.
- Disk usage may continue to grow.

**Recovery:**

- For an NGINX log, validate the configuration and ask NGINX to reopen its log files:

  ```bash
  sudo nginx -t
  sudo nginx -s reopen
  ```

- For another process, restart only that process when it is safe.
- Confirm that the entry disappears from `lsof +L1` and that `df -hT` shows free space.

**Prevention:**

- Use `logrotate` with the correct NGINX `postrotate` action.
- Do not remove an active log with `rm`.

## Step 5: Check Ubuntu logs

- Ubuntu still runs operating-system services when NGINX is the only application.

**Commands:**

```bash
sudo journalctl --disk-usage
sudo du -xhd1 /var/log 2>/dev/null | sort -h
sudo journalctl --since "1 hour ago" --no-pager | tail -n 200
```

**What I expect:**

- A kernel, network, login, monitoring, or NGINX message repeats many times.
- Persistent journal files under `/var/log/journal` are large.
- A text log such as `syslog`, `kern.log`, or `auth.log` is large when the matching
  logging service is installed.
- Local journal or logrotate limits were changed or are not suitable for the VM.

- `SystemMaxUse` defaults to 10% of the filesystem.
- `SystemKeepFree` defaults to 15% of the filesystem.
- Both calculated defaults are capped at 4 GB.
- Journald uses the stricter limit.
- On this 64 GB filesystem, normal journal use is capped at 4 GB.
- Journald alone is unlikely to explain 99% usage unless its limits changed.

**Impact:**

- The VM may lose system and audit logs.
- Other host writes may fail.

**Recovery:**

1. Fix or stop the source of repeated messages.
2. Rotate and remove old archived journal data:

   ```bash
   sudo journalctl --rotate
   sudo journalctl --vacuum-size=1G
   ```

3. Confirm the new journal size.

**Prevention:**

- Set explicit `SystemMaxUse` and `SystemKeepFree` values.
- Alert on abnormal journal growth.

## Step 6: Run global checks only if the usage is still unexplained

**Commands:**

```bash
sudo du -xhd1 / 2>/dev/null | sort -h
sudo find / -xdev -type f -size +500M -printf '%s %p\n' 2>/dev/null \
  | sort -n | tail -n 50
sudo journalctl -k --since "2 hours ago" --no-pager | tail -n 200
```

- `-x` and `-xdev` keep the searches on the root filesystem.

**What I check:**

- Which top-level directory is largest?
- Who owns each large file?
- Is the file still growing or open?
- Is `df` usage much higher than the total reported by `du`?
- Does the kernel report I/O errors or a read-only filesystem?
- Is the data expected on an NGINX router?

## Other possible causes

### Cause A: Too many small files

**Commands:**

```bash
df -i
sudo find / -xdev -type f -printf '%h\n' 2>/dev/null \
  | sort | uniq -c | sort -n | tail -n 30
```

**What I expect:**

- A cache, temporary, or queue directory contains many small files.

**Impact:**

- The VM cannot create new files.
- Logs, PID files, sockets, and temporary files may fail.
- The error can appear even when free bytes remain.

**Recovery:**

- Stop the process creating the files.
- Remove confirmed disposable files in controlled batches.
- Recheck `df -i`.

### Cause B: Crash dumps or abandoned temporary files

**Commands:**

```bash
sudo du -xhd1 /var/lib/systemd/coredump /var/crash /tmp /var/tmp \
  2>/dev/null | sort -h
sudo coredumpctl list
```

**What I expect:**

- Large files appear under `/var/lib/systemd/coredump` or `/var/crash`.
- Large files may also appear under `/tmp` or `/var/tmp`.
- Their timestamps match a crash loop, test, or deployment.

**Impact:**

- A crash loop can fill the disk quickly.
- Routing or monitoring capacity may be reduced.

**Recovery:**

- Save one useful dump outside the VM.
- Stop the crash loop.
- Remove confirmed old dumps or temporary files.

### Cause C: The partition or filesystem is too small

**Commands:**

```bash
lsblk -f
findmnt
df -hT
```

**Evidence:** `lsblk -f` shows a 64 GB disk, but `df -hT` shows a smaller filesystem.

**Impact:** Some purchased disk capacity is not available to Ubuntu.

**Recovery:**

- Take a snapshot.
- Identify the correct block device and partition.
- Grow the partition.
- Grow the filesystem with the correct filesystem-specific command.

### Cause D: Filesystem, mount, or storage problem

**Commands:**

```bash
findmnt
df -hT
sudo du -xsh / 2>/dev/null
sudo lsof +L1
sudo journalctl -k --since "2 hours ago" --no-pager | tail -n 200
```

**Evidence:**

- Kernel messages show I/O or filesystem errors.
- The filesystem is remounted as read-only.
- `df` reports much more usage than `du`.
- Deleted-open files have already been ruled out.
- Data may be hidden under a mount point.

**Impact:** Data integrity and NGINX availability are at risk.

**Recovery:**

- Move traffic away from the VM.
- Take a snapshot.
- Replace a failing disk.
- Repair a damaged filesystem offline while it is unmounted.
- Inspect hidden data from a maintenance or rescue environment.

### Cause E: Unexpected data or possible compromise

**Commands:**

```bash
sudo ss -plant
sudo systemctl list-units --type=service --state=running
sudo systemctl list-timers --all
```

**Evidence:**

- Unknown files or owners appear.
- Unknown processes or services are running.
- Unknown scheduled jobs or network connections appear.

**Impact:** Availability, confidentiality, and integrity may be at risk.

**Recovery:**

- Move a known accidental file to the correct storage.
- Fix the process or job that created it.
- If compromise is possible, isolate the VM.
- Preserve evidence and rotate exposed credentials.
- Rebuild the VM from a trusted image.

## Step 7: Validate and restore traffic

**Commands:**

```bash
df -hT
df -i
sudo lsof +L1
sudo nginx -t
systemctl is-active nginx
curl -sS -o /dev/null -w '%{http_code}\n' http://127.0.0.1/
```

**What I check:**

- Disk blocks and inodes have enough free space.
- Disk usage is no longer growing quickly.
- No large deleted-open file remains.
- The NGINX configuration is valid.
- NGINX is active and returns the expected status.

**Restore traffic:**

- Add traffic back slowly.
- Watch latency, request rate, and errors.
- Watch upstream health, NGINX restarts, and disk growth.

## Step 8: Prevent the problem from happening again

| Area | Action |
|---|---|
| NGINX logs | Rotate by time and size, compress old logs, and limit retention |
| External logging | Send logs off the VM with a limited local buffer |
| NGINX temporary data | Set request-size, buffer, temporary-file, and timeout limits |
| NGINX cache | Set `max_size`, `inactive`, and `min_free`; consider a separate filesystem |
| Ubuntu logs | Set journal limits and verify logrotate for text logs |
| Monitoring | Alert on free bytes, free inodes, growth rate, and predicted time until full |
| Availability | Run at least two NGINX VMs so one can be drained safely |
| Operations | Test log rotation and cleanup after configuration changes |

- Adding disk space can reduce the immediate risk.
- Adding disk space is not the final fix.
- Stop the source of growth before closing the incident.
- Add a permanent limit or cleanup policy.
