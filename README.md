# OrderFlow on AWS ECS Fargate

A small order system made of three services (frontend, API, worker), deployed to AWS ECS Fargate with Terraform. It runs over HTTPS on my own domain, and GitHub Actions pipelines build, deploy and destroy it.

I built this to practise Docker, Terraform and CI/CD together. The app itself is simple on purpose. Most of the work is in the infrastructure and the pipelines.

## How it works

<img width="3160" height="2420" alt="Architecture diagram of OrderFlow on AWS ECS Fargate" src="https://github.com/user-attachments/assets/1b6ffdba-17f2-416b-9d40-ebe24406f28d" />

```
Browser
   |  HTTPS (443), HTTP (80) redirects to HTTPS
   v
Application Load Balancer (ACM certificate, Route 53 alias record)
   |-- /api/*  -> API target group      -> api service      (port 3000)
   |-- default -> frontend target group -> frontend service (port 8080)

api      saves the order to RDS PostgreSQL as PENDING, then sends the order ID to SQS
worker   reads from SQS, sets PROCESSING, then COMPLETED or FAILED
         messages that fail 3 times go to a dead-letter queue
```

The page checks `/api/orders` every 2 seconds, so you can watch an order go from PENDING to COMPLETED. The services never call each other directly, they only talk through the queue. If you enter the customer name `fail`, the worker fails the order on purpose, which lets you see the retries and the dead-letter queue.

## Project structure

```
.
├── app/
│   ├── api/                  Express API
│   ├── worker/               SQS consumer
│   ├── frontend/             Static page served by nginx
│   └── elasticmq/            Local SQS emulator config (Compose only)
├── infra/
│   ├── modules/
│   │   ├── networking/       VPC, subnets, NAT, security groups
│   │   ├── load_balancer/    ALB, target groups, listeners
│   │   ├── dns/              ACM certificate, DNS validation, Route 53 alias record
│   │   ├── ecs/              Cluster, task definitions, services, log groups
│   │   ├── iam/              Execution role and per-service task roles
│   │   ├── rds/              PostgreSQL with an RDS-managed password in Secrets Manager
│   │   └── sqs/              Orders queue and dead-letter queue
│   ├── main.tf               Root module
│   ├── variables.tf          Input variables
│   ├── terraform.tf          Versions and S3 backend
│   └── terraform.tfvars.example  Example values (copy to terraform.tfvars)
├── bootstrap/                State bucket, ECR repositories and the GitHub Actions OIDC roles
├── .github/workflows/        The four pipelines
├── docker-compose.yaml       Local environment
└── .env.example              Variables for local Compose
```

## Running it locally

You need Docker with Compose.

```bash
cp .env.example .env     # fill in the three values
docker compose up --build
```

Then open http://localhost:8080. Compose starts PostgreSQL and ElasticMQ (an SQS-compatible emulator) next to the three services. `docker compose down -v` stops everything and removes the database volume.

## Docker images

- Multi-stage builds for the API and worker: the first stage installs dependencies with `npm ci` from a committed `package-lock.json`, and the final stage only copies `node_modules` and the app file.
- Pinned base image tags and a `.dockerignore` for each service.
- Images are scanned with Trivy before they are pushed. A fixable CRITICAL or HIGH vulnerability fails the pipeline, so the image never reaches ECR.
- The API and worker run as the non-root `node` user. The frontend uses the unprivileged nginx image on port 8080.
- No secrets are in the images. Locally they come from `.env`. On AWS the database password is stored in Secrets Manager and ECS passes it to the container at startup.

## Infrastructure

- Two public and two private subnets across two availability zones, with one NAT gateway for outbound traffic from the private subnets.
- Fargate tasks sit in the private subnets. Only the load balancer is public.
- Security groups: the ALB allows 80 and 443 from anywhere, the tasks only accept traffic from the ALB, and the database only accepts port 5432 from the tasks.
- Each service has its own IAM task role (the API can send to SQS, the worker can receive and delete). They share one execution role.
- The HTTPS listener uses a TLS 1.2+ security policy.
- Each ECS service has the deployment circuit breaker turned on, so a deployment that can't start healthy tasks rolls back on its own. Terraform also waits for the services to be stable, so a failed deploy shows up as a failed pipeline.
- Terraform state is in S3 with native locking (`use_lockfile`). The bucket has versioning so an old state can be restored, blocks all public access, and has `prevent_destroy`.
- ECR tags are immutable, so a commit SHA always points to the same image.
- Deploy and destroy share a `concurrency` group, so two Terraform applies never run at the same time.

### Deploying your own copy

1. You need an AWS account and credentials for the first manual steps.
2. You need a domain with a public Route 53 hosted zone for the name you want to use. If the domain is registered somewhere else, add NS records there pointing the subdomain to Route 53.
3. Change the state bucket name in `infra/terraform.tf` (bucket names are global) and create the bucket from `bootstrap/`.
4. Apply `bootstrap/` to create the ECR repositories and the two GitHub Actions roles (a deploy role and a read-only plan role). It uses the GitHub OIDC provider that already exists in my account, so create that provider first if you don't have one, and change the repository in the trust policy to yours.
5. In the GitHub repository, add three Actions variables: `AWS_ROLE_ARN` (the deploy role from step 4), `AWS_PLAN_ROLE_ARN` (the plan role from step 4) and `DOMAIN_NAME`. Also create an environment called `production` with a required reviewer, since that is the approval step for deployments.

## Pipelines

The Terraform steps run from the `infra/` folder. All of them log in to AWS with OIDC, so there are no access keys stored in GitHub. There are two roles. Plans use a read-only role that any branch or pull request can use. Changes use a deploy role that only the `main` branch and the `production` environment can use.

| Pipeline | When it runs | What it does |
|---|---|---|
| Image build and push | Push to `main` that changes `app/**`, or manually | Builds the three images, scans them with Trivy and pushes them to ECR tagged with the commit SHA |
| Plan and validate | Pull request, push to `feature/**`, or manually | Runs `terraform fmt`, `validate`, `tflint`, a Trivy scan, then `terraform plan` |
| Deploy | After a successful image build and push | Runs `terraform plan` with the new image tag, waits for approval on the `production` environment, then runs `terraform apply` |
| Destroy | Manually only | You have to type `destroy` to confirm, then it waits for approval on the `production` environment and runs `terraform destroy` |

Every image is tagged with the commit SHA. When the image pipeline finishes, the deploy pipeline starts on its own and gives Terraform the same SHA as `image_tag`, so the running version always matches a commit. Nothing has to be typed in by hand.

## Decisions and trade-offs

- **ECR is created in `bootstrap/`.** The repositories have to exist before images can be pushed, and the images have to exist before ECS can start tasks. I used to create them in the image pipeline with `terraform apply -target`, but that skipped the `production` approval. Now the image pipeline only builds and pushes, and every infrastructure change goes through the approved deploy.
- **Plan artifacts are kept for one day**, because plan files can contain sensitive values.
- **The deploy role has broad permissions** (for example `iam:*` and `ec2:*`). Only `main` and the `production` environment can use it, and plans use a separate read-only role. In a real setup I would still limit it to specific resources.
- **The Terraform Trivy scan only reports.** It uses `exit-code: 0`, so findings show up in the logs but don't fail the pipeline. The image scan does block.
- **The worker has no health check.** It isn't behind the load balancer, so if it hangs without crashing, ECS won't replace it. I'd add a CloudWatch alarm on the age of the oldest message in the queue.
- **One NAT gateway** to keep the cost down. For production I'd use one per availability zone.
- **TLS ends at the load balancer.** Traffic between the ALB and the tasks inside the VPC is plain HTTP.
- **Terraform-only changes don't trigger a deploy yet.** The deploy pipeline starts from the image pipeline, so a change that doesn't touch `app/` won't start it.

## Problems I hit and how I fixed them

- **Moving ECR between stacks nearly deleted my images.** I moved the ECR repos from `infra/` to `bootstrap/` with an `import` block on one side and a `removed` block with `destroy = false` on the other. A destroy plan showed `terraform destroy` ignores `removed` and would still delete the repos. I ran `terraform state rm module.ecr` in `infra/` so only bootstrap owns them.
- **RDS failed to create after switching to a managed password.** The error was `KMSKeyNotAccessibleFault`. CloudTrail showed `kms:DescribeKey` was denied for the deploy role, because RDS now creates the secret and checks the KMS key with the caller's permissions. I added `kms:DescribeKey` and `kms:CreateGrant` to the deploy role.

## What I'd improve next

- A CloudWatch alarm on the age of the oldest SQS message, so a stuck worker gets noticed.
- Make the region a variable instead of hardcoding it, and use `for_each` for the subnets.
- Pin GitHub Actions to commit SHAs and post the Terraform plan as a PR comment.
- Trigger a deploy on Terraform-only changes, not only after an image build.

## Cost and cleanup

The NAT gateway, load balancer and RDS instance are billed by the hour, so destroy the stack when you're done. The easiest way is to run the **Destroy infrastructure** workflow from the Actions tab. To do it from your own machine instead:

```bash
cd infra
terraform destroy -var="image_tag=x" -var="domain_name=your.domain.com"
```

`image_tag` has no default, so Terraform asks for it on every command. A destroy doesn't use it, so any value works. If you have a `terraform.tfvars` with `domain_name` in it, you can leave the second `-var` out.

The state bucket, ECR repositories and OIDC roles in `bootstrap/` stay, so the pipelines can deploy again later.

## Screenshots

### The app running on my domain

The site served over HTTPS on `orderflow.maslamah.co.uk`. Orders move from PENDING to PROCESSING to COMPLETED as the worker picks them up from SQS.

<img width="2880" height="1800" alt="OrderFlow app running on orderflow.maslamah.co.uk with orders in different states" src="https://github.com/user-attachments/assets/0fa942ef-297e-4cae-952d-2f4a76c29429" />

### Deploy pipeline

Terraform plan, then a manual approval on the `production` environment, then Terraform apply.

<img width="2878" height="1446" alt="Deploy pipeline run with Terraform Plan and Terraform Apply both succeeded after approval" src="https://github.com/user-attachments/assets/b29b0aa9-7e61-4e21-97e0-43a72dcb83d1" />
