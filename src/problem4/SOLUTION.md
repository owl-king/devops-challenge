# Problem 4: Ship It Twice
## Assumptions

- The backend and frontend are in separate GitHub repositories.
- Each repository has its own workflow at `.github/workflows/deploy.yml`.
- Both applications use Node.js and commit their lockfiles.
- Both applications provide `lint`, `test`, and `build` npm scripts.
- The backend has a multi-stage `Dockerfile`, runs as a non-root user, and provides a `GET /health` endpoint.
- The frontend build writes static files to `dist/`.
- The default branch is `main`. A merge to `main` starts a production release.
- GitHub has a protected environment named `production`, with approval required before deployment.
- GitHub Actions connects to AWS using OIDC. Long-lived AWS keys are not stored in GitHub.
- Backend Docker images are stored in a private ECR repository.
- The one backend EC2 instance has Docker, AWS CLI, `curl`, and the SSM agent installed. It does not need public SSH access.
- The EC2 instance can pull images from ECR and read runtime secrets from AWS Secrets Manager or Parameter Store.
- The frontend is stored in a private S3 bucket and served through CloudFront for HTTPS and caching.
- AWS resources already exist. The workflows only build, scan, and deploy the applications.
- AWS names, IDs, URLs, and role ARNs are stored as GitHub environment variables.
- Runtime secrets stay in AWS Secrets Manager or Parameter Store and are not passed through GitHub.

## Files

- Copy `.github/workflows/backend.yml` to `.github/workflows/deploy.yml` in the backend repository.
- Copy `.github/workflows/frontend.yml` to `.github/workflows/deploy.yml` in the frontend repository.
- Copy `scripts/ssm-backend-command.sh` to `scripts/` in the backend repository.
- Install `ec2/deploy.sh` as `/opt/backend/bin/deploy.sh` on EC2.
- Install `ec2/rollback.sh` as `/opt/backend/bin/rollback.sh` on EC2.

## Required setup

- Both GitHub repositories need a protected environment named `production`.
- Both environments need `AWS_REGION` and `AWS_DEPLOY_ROLE_ARN` variables.
- The backend also needs `ECR_REPOSITORY`, `BACKEND_SSM_TARGET`, and `BACKEND_HEALTH_URL`.
- The frontend also needs `FRONTEND_BUCKET`, `CLOUDFRONT_DISTRIBUTION_ID`, and `FRONTEND_URL`.
- The EC2 instance needs an `Application` tag matching `BACKEND_SSM_TARGET`.
- Nginx must send API traffic to the `backend_app` upstream created by the deployment script.
- `/opt/backend/backend.env` must contain the backend runtime settings.
- GitHub Secret Scanning should be enabled in both repositories.
- The backend GitHub role needs ECR push, EC2 read, and SSM command access.
- The frontend GitHub role needs access to its S3 bucket and CloudFront distribution.
- The EC2 role needs ECR pull, CloudWatch Logs, and runtime secret access.

## Pipeline design

### Backend pipeline
![Backend](assets/backend.png)

### Frontend pipeline

![Frontend](assets/frontend.png)

## Backend: Docker, ECR, and EC2

### Continuous integration and image publication

- Run `npm ci` to install the exact versions in the lockfile.
- Run linting, unit tests, integration tests, and the production build.
- Use GitHub Dependency Review to check new packages and licenses.
- Use CodeQL to scan the source code.
- Use Trivy in CI and GitHub Secret Scanning to find exposed keys and passwords.
- Build the Docker image with Docker Buildx and a multi-stage Dockerfile.
- Use Trivy to scan the image. High or critical issues block the release.
- For a pull request, save the scan reports and stop. Do not connect to AWS.
- For a push to `main`, connect to AWS with GitHub OIDC and push the image to ECR.
- Use an ECR tag that includes the Git commit SHA for easy tracking.
- Deploy the image by its `sha256` digest, not by a tag such as `latest`.
- Enable ECR enhanced scanning to find new issues after the image is published.

### Deployment to EC2

- Wait for approval from the GitHub `production` environment.
- Use AWS SSM to send the image digest to EC2. SSH access is not needed.
- Wait for the SSM command and return its result to GitHub Actions.
- Use the EC2 instance role to log in to ECR and pull the exact image digest.
- Save the current image digest before starting the new container.
- Read runtime secrets from AWS Secrets Manager or Parameter Store.
- Start the new container on the unused blue or green port.
- Call the new container's `/health` endpoint.
- Keep the old container active if the new container is not healthy.
- Use Nginx to send traffic to the new container after it becomes healthy.
- Check the public health URL from GitHub Actions.
- Keep the previous image for rollback and remove old images after the retention period.
- Give the GitHub and EC2 roles only the AWS permissions they need.

### Backend rollback

- Do not switch traffic if the new container fails its first health check.
- Switch Nginx back to the old container if the public health check fails.
- Allow a manual rollback by entering an older ECR image digest.
- Check that the old image exists in the expected ECR repository before using it.
- Deploy the old image directly. Do not rebuild it.
- A single EC2 instance is still a single point of failure. Multiple instances and an Application Load Balancer are needed for high availability.

## Frontend deployment to S3

- Run `npm ci`, linting, tests, and the production build.
- Use Dependency Review, CodeQL, and Trivy secret scanning before deployment.
- Scan `dist/` for exposed secrets.
- Save the exact `dist/` output as a GitHub Actions artifact.
- Wait for approval from the GitHub `production` environment.
- Upload hashed JavaScript, CSS, fonts, and images to S3 first.
- Give hashed files a long cache time because their names change when their content changes.
- Upload `index.html` last with `Cache-Control: no-cache, no-store, must-revalidate`.
- Invalidate only the CloudFront entry files, not every hashed file.
- Check the public CloudFront URL after deployment.
- Keep the S3 bucket private and let CloudFront access it with Origin Access Control.
- Give the GitHub role access only to the frontend bucket and CloudFront distribution.

### Frontend rollback

- Keep old hashed files for a set period so old browser sessions still work.
- Restore an older release by deploying its saved `dist/` artifact.
- Upload the old `index.html` last and invalidate it in CloudFront.
- Enable S3 versioning as another way to recover changed or deleted files.
- Use an S3 lifecycle rule to remove old files after the retention period.

## Deliberately left out

- **AWS setup:** The solution assumes that AWS resources and GitHub environments already exist. They should be created with Terraform or CloudFormation.
- **Database changes:** No database or migration tool was provided, so database migrations are not included.
- **High availability:** One EC2 instance is still a single point of failure. Multiple instances and a load balancer are not included.
- **Rollback from monitoring alarms:** The backend rolls back a failed deployment, but it does not roll back later because of a CloudWatch alarm.
- **Notifications:** Slack, PagerDuty, Datadog, and similar tools are not connected.
- **Browser tests:** No user flows or test environment were provided, so the pipeline only runs build tests and basic health checks.
