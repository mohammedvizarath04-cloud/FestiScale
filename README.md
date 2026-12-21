 FestiScale — Keep Winter Festivals Running

**Winter Hacks | AWS Cloud & Serverless Computing**

Built by Mohammed Vizarath

## The Problem

Winter is a season of college festivals, Christmas celebrations, New Year events and concerts. When tickets go live, hundreds of people may try to book at the same time.

Traditional ticket booking websites can become slow or even crash during these sudden traffic spikes.

This made me think: why not build a platform that can handle changing demand using cloud computing?

## My Solution

FestiScale is a serverless ticket booking platform built using AWS.

Instead of processing every booking immediately, the platform places incoming requests in a queue. A separate Lambda function processes these requests and stores confirmed bookings in DynamoDB.

The idea is simple: let the queue absorb the winter rush rather than overwhelm the database.

## Features

- Festival-themed ticket booking website.
- General, VIP and VVIP ticket categories.
- Asynchronous ticket booking.
- Interactive festival traffic simulation.
- Live AWS monitoring dashboard.
- Admin dashboard for confirmed bookings.
- Infrastructure automation using Terraform.

## Architecture

```text
User
  |
Amazon S3 (Frontend)
  |
API Gateway
  |
Ticket API Lambda
  |
Amazon SQS
  |
Order Processor Lambda
  |
Amazon DynamoDB

CloudWatch → Monitoring and Alarms
```

## Technologies Used

| Technology | Purpose |
|---|---|
| HTML, CSS, JavaScript | Frontend |
| Python 3.12 | Backend |
| AWS Lambda | Serverless computing |
| API Gateway | API management |
| Amazon SQS | Message queuing |
| DynamoDB | Database |
| Amazon S3 | Website hosting |
| CloudWatch | Monitoring |
| Terraform | Infrastructure as Code |

## Testing Results

I deployed FestiScale on AWS and performed a real load test against the booking API.

| Metric | Result |
|---|---|
| Total requests | 100 |
| Accepted requests | 100 |
| Failed requests | 0 |
| Throttled requests | 0 |
| Average response time | 769 ms |
| P95 latency | 907.1 ms |

The dashboard also simulates festival crowds of up to 10,000 attendees to visualize scaling behavior. This is a simulation, not an actual 10,000-user load test.

## Project Structure

```text
festiscale/
├── frontend/
├── backend/
├── terraform/
├── load-test/
└── README.md
```

## Deployment

Requirements: AWS CLI, Terraform and Python 3.12.

```powershell
cd terraform
terraform init
terraform validate
terraform plan
terraform apply
```

Open the deployed website:

```powershell
Start-Process (terraform output -raw website_url)
```

To remove the AWS resources after testing:

```powershell
terraform destroy
```

Use the same deployment variables during cleanup. AWS charges may apply. Keep credentials, admin tokens and Terraform state files private. Use fictional attendee data and localhost for admin access.

## What I Learned

Building FestiScale helped me understand how serverless computing, message queues, databases and infrastructure automation work together in a real cloud deployment.

It also gave me practical experience with AWS monitoring, debugging and load testing.

## Future Improvements

- CloudFront with HTTPS.
- Secure user authentication.
- Real-time ticket availability.
- Payment integration.
- CI/CD using GitHub Actions.
- Larger-scale performance testing.

---

**FestiScale — When winter crowds grow, the cloud scales.**

Built for Winter Hacks.
