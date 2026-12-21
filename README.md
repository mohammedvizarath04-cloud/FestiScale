# FestiScale — Festival without limits

**Winter Hacks | AWS serverless, event-driven festival ticketing**

## Problem
Festival ticket demand arrives in unpredictable bursts. A synchronous web app that writes every order directly to a database can saturate its compute and database capacity. Slow responses and retries amplify congestion.

## Solution
Accept validated bookings through API Gateway and Lambda, persist each order to SQS, then return HTTP 202 immediately after SQS acknowledges it. A separate Lambda consumer processes orders asynchronously into on-demand DynamoDB. The queue buffers bursts; the consumer can scale independently. The demo dashboard has two explicitly separated modes: AWS telemetry and a visual traffic/scaling simulation.

## Architecture

```text
Browser
   |-- (Future: CloudFront HTTPS + private S3/OAC)
   +-- S3 static website (HTTP; public demo assets only)
   |
   +-- HTTPS API Gateway HTTP API
          |-- POST /book ---------+
          |-- GET /metrics        |  Ticket API Lambda (Python 3.12)
          |-- GET /bookings ------+  admin token required for bookings
                                  |
              +-------------------+-------------------+
              |                                       |
              v                                       v
        SQS Standard Queue                     DynamoDB Scan (admin)
              |                                       ^
              v                                       |
        Order Processor Lambda -----------------------+
        batch 10, concurrency ceiling 5          DynamoDB on-demand
              |
              +-- repeated failures --> SQS DLQ

CloudWatch: API/Lambda logs, request and invocation metrics, queue alarms
In-memory TTL cache: Lambda metric cache (future ElastiCache integration)
```

S3 serves HTML/CSS/JS; the browser calls API Gateway directly. No EC2, NAT gateway, VPC attachment, actual ElastiCache, CloudFront distribution or EC2 Auto Scaling group is created. The displayed 2–20 workers and 100–10,000 crowd are **simulation**, not measured concurrency or a validated capacity claim. Real Lambda scaling is managed by AWS, subject to service quotas and the worker's configured cap of five concurrent invocations.

## Project structure

```text
festiscale/
  frontend/   index.html, style.css, app.js
  terraform/  main.tf, variables.tf, outputs.tf
  backend/    book_ticket.py, process_order.py, requirements.txt
  load-test/  load_test.py
  README.md
```

## Deploy in 5 minutes (target, after prerequisites)

Use Windows PowerShell in VS Code. Install [AWS CLI v2](https://docs.aws.amazon.com/cli/latest/userguide/getting-started-install.html), [Terraform](https://developer.hashicorp.com/terraform/install) (>=1.5), and Python 3.12. Restart VS Code after installation if commands are not found. Sign in with IAM Identity Center or a deployment IAM identity authorized to create these resources, not the AWS root user. Do not share credentials.

```powershell
aws --version
terraform version
python --version
```

If using AWS IAM Identity Center:

```powershell
aws configure sso
aws sso login --profile YOUR_PROFILE
$env:AWS_PROFILE = "YOUR_PROFILE"
```

If instead using an IAM deployment identity with access keys, enter them in the AWS CLI prompt (never in source files or chat):

```powershell
aws configure
# Default region name: us-east-1
# Default output format: json
```

Check the account and region:

```powershell
aws sts get-caller-identity
aws configure list
```

Open the extracted `festiscale` directory in VS Code. In its terminal:

```powershell
cd terraform
terraform init
terraform fmt
terraform validate
terraform plan -out=demo.tfplan
terraform apply demo.tfplan
terraform output
```

Terraform packages both Python files and uploads the frontend with the API endpoint injected automatically. No manual Lambda ZIP packaging, pip install, or HTML editing is needed. The provider and IAM setup may take more than five minutes.

```powershell
$api = terraform output -raw api_url
$site = terraform output -raw website_url
Start-Process $site
```

For admin access, run the following **privately**, copy the generated token, then enter it into the page's admin form. Never show the token on a projector or commit it to Git. Prefer the localhost method below for the admin view.

```powershell
terraform output -raw admin_token
```

### If S3 public access is blocked or you want a safer local demo

An account-level S3 Block Public Access policy can prevent the public bucket policy; don't disable account-wide protections. If a public deployment failed, Terraform retains successful resources in state. From `terraform`:

```powershell
terraform apply -var="public_website=false"
$api = terraform output -raw api_url
cd ../frontend
python -m http.server 8000 --bind 127.0.0.1
```

In another PowerShell terminal opened in the `festiscale` root:

```powershell
$api = terraform -chdir=terraform output -raw api_url
Start-Process "http://localhost:8000/?api=$api"
```

The API still runs in AWS and accepts the configured localhost origin. You can also use this local method when the public website is enabled. If port 8000 is occupied, stop the process using it; CORS currently allows only port 8000 for local hosting. Stop the server with Ctrl+C. A pure offline UI preview is available without Terraform by running the Python server and opening `http://localhost:8000`; only the simulation works offline.

### Optional cost alert

Review Billing and your credit balance **before deployment**. To create an account-wide $1 monthly AWS Budget with an alert at 50% (not a hard cap), run `terraform apply -var="budget_email=YOUR_EMAIL"` from terraform (also pass `-var="public_website=false"` if you used that option). Keep variables consistent between applies. Alternatively create a budget via Billing console. No budget is created by default.

## Smoke test

From the `terraform` directory:

```powershell
$api = terraform output -raw api_url
$body = @{name="Demo Attendee";email="demo@example.com";ticket_type="VIP";quantity=2} | ConvertTo-Json
$r = Invoke-RestMethod -Uri "$api/book" -Method Post -ContentType "application/json" -Body $body
$r
# Expected: Booking Queued, status QUEUED, a booking_id
Start-Sleep -Seconds 5
$token = terraform output -raw admin_token
Invoke-RestMethod -Uri "$api/bookings" -Headers @{"x-admin-token"=$token}
Invoke-RestMethod -Uri "$api/metrics"
Remove-Variable token
```

SQS processing is asynchronous: if the record is not yet in the ledger, refresh after a few seconds. CloudWatch minute-level metrics can take several minutes to appear. HTTP 202 only proves queue acceptance, not final confirmation. `GET /bookings` without the token should return HTTP 401.

## Load test

The UI's **Simulate 1000 Users** sends exactly 100 actual POSTs with fictional data (five concurrent client loops, paced), while the visual model represents 1000 attendees and 2–20 workers. It reports accepted, failed/unknown and throttled requests; it does not silently retry. Run the CLI alternative from `terraform`:

```powershell
$api = terraform output -raw api_url
python ../load-test/load_test.py --api $api --requests 100 --workers 5 --rate 12 --yes
```

The CLI reports actual HTTP status counts and measured mean and P95 latency. It is intentionally capped at 100 requests per invocation. Use only your own API; don't run both tests together unless deliberately measuring throttling. No Locust installation required. Do not claim 10,000 simultaneous users have been load tested.

## Monitoring / troubleshooting

AWS console: region **US East (N. Virginia)**. CloudWatch > Log groups: `/aws/lambda/<api name>`, `/aws/lambda/<worker name>`, `/aws/apigateway/<api name>`. CloudWatch > Alarms: queue backlog >=50, DLQ >=1, API Lambda errors >=1. No SNS notifications configured; inspect alarm status in the console. API Lambda errors alarm catches unhandled invocation errors, not every handled HTTP 5xx. API Gateway access logs contain status and latency but no request body. SQS > select orders queue > Monitoring. DynamoDB > Tables > Explore table items. For logs from PowerShell in `terraform`:

```powershell
$apiFn = terraform output -raw api_function
$workerFn = terraform output -raw worker_function
aws logs tail "/aws/lambda/$apiFn" --since 10m --region us-east-1
aws logs tail "/aws/lambda/$workerFn" --since 10m --region us-east-1
```

- `403` website: use private bucket + local frontend as above.
- `401` admin: retrieve the current generated token.
- `429`: throttling, not a confirmed booking. Do not automatically retry ambiguous timeouts.
- API unavailable: confirm `api_url`, region, IAM permissions, Lambda logs and API Gateway routes.
- Blank metric: missing/delayed CloudWatch data, not zero. SQS attributes are approximate. API rate includes API routes, including dashboard polling; Lambda invocation count includes the API and worker functions (worker invocations are batches, not orders).
- If Lambda quotas or account plan restrictions prevent deployment, resolve the quota/permission or use visual-only mode. The worker mapping has a concurrency ceiling of five; no reserved concurrency is allocated.

## Demo script (3 minutes)

1. Open the website: explain festival burst demand and the asynchronous pipeline.
2. Book a fictional VIP ticket: show the returned booking ID and 202 queue acceptance. Open the admin ledger with the private token (prefer local page), and show the confirmed record from DynamoDB.
3. Click **Simulate Festival Spike**: crowd 100 → 10,000, illustrative traffic graph, queue backlog and worker count 2 → 20 → 2. Tell judges explicitly that this is a simulation.
4. Click **Simulate 1000 Users**: send 100 real requests, display actual status counts, then refresh the ledger. Load additional pages if necessary.
5. Switch to AWS Live, inspect CloudWatch logs, SQS metrics, and DynamoDB. Actual metrics may lag the test. Explain that the architecture decouples acceptance from processing, not that production-scale throughput has been proven.

## Security and cost

- Separate least-privilege Lambda execution roles; scoped SQS/DynamoDB/log permissions. CloudWatch read permission requires wildcard resource. S3 SSE-S3, SQS SSE-SQS, DynamoDB default encryption at rest. No payment processing, actual event inventory, email delivery, or identity verification.
- Public S3 HTTP static demo is not a secure production deployment. Use fictional data only; use localhost for admin access. CORS is not authentication. Booking route is intentionally public with API throttling; the admin route requires a random token sent to the HTTPS API. Token is in Lambda environment and Terraform state; protect state and plan files. Do not commit `.terraform/`, `*.tfstate*`, `*.tfplan`, ZIPs, AWS credentials or tokens.
- SQS retries and DLQ; conditional DynamoDB put suppresses duplicate SQS deliveries for the same booking ID. Separate HTTP submissions can still create separate booking IDs; client idempotency keys, inventory controls, and proper authorization are future work.
- Designed for small Free Tier/credit-friendly demos, **not guaranteed zero cost**. AWS account plan and credits determine charges; API Gateway, S3, on-demand DynamoDB, SQS, Lambda, logs and metrics can incur charges, particularly on paid plans or exhausted credits. Check https://aws.amazon.com/free/free-tier-faqs/ and billing. Polling continues every 30 seconds while the page is visible; close it after the demo. Log retention is three days; queues and tables remain until destroyed.

## Cleanup (mandatory)

Close demo browser tabs and stop the load test/local HTTP server. In the `terraform` folder:

```powershell
terraform destroy
```

Confirm the prompt after checking the resources to delete. This removes the demo bookings and bucket contents permanently. If you used a different variable configuration, supply the same `-var` flags. Do not delete Terraform state until destroy completes. Verify CloudWatch, S3, Lambda, SQS, DynamoDB, API Gateway and Billing afterward. Billing data may lag. Do not destroy unrelated AWS resources.

## Future scope

CloudFront with private S3 origin and OAC; Amazon Cognito admin authentication; AWS WAF with rate limits where supported (for example CloudFront); inventory transaction and client idempotency; ElastiCache for shared read cache; CloudWatch dashboards and notifications; GitHub Actions CI/CD with OIDC and protected Terraform state. Benchmark 1k/10k real concurrent users in a controlled account with quotas, budget, and explicit SLOs before making capacity claims.

## Interview Q&A

**Why SQS between Lambda functions?** It buffers bursts, decouples producers and consumers, and supports retries/DLQ. A 202 response can be returned after durable queue acceptance instead of waiting for a DynamoDB write.

**How do you prevent duplicate writes with Standard SQS?** Standard queues provide at-least-once delivery; the worker uses a conditional DynamoDB put on booking_id. A repeated delivery of the same booking is treated as success, while other failed messages are retried via partial-batch failure responses.
