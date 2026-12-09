# OrderFlow on AWS ECS Fargate

A small order system with three services (frontend, API, worker), running on AWS ECS Fargate and built with Terraform. It runs over HTTPS on my own domain, and GitHub Actions builds, deploys and destroys it.

I built this to practise Docker, Terraform and CI/CD together. The app is kept simple on purpose. Most of the work is in the infrastructure and the pipelines.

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

The page polls `/api/orders` every 2 seconds, so you can watch an order go from PENDING to COMPLETED. The API and worker don't call each other, they only talk through the queue. If you use the customer name `fail`, the worker fails the order on purpose so you can see the retries and the dead-letter queue.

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
│   │   ├── rds/              PostgreSQL, password managed by RDS in Secrets Manager
│   │   └── sqs/              Orders queue and dead-letter queue
│   ├── main.tf               Root module
│   ├── variables.tf          Input variables
│   ├── outputs.tf            App URL, cluster and service names
│   ├── terraform.tf          Versions, S3 backend and default tags
│   └── terraform.tfvars.example
├── bootstrap/                State bucket, ECR repositories and the GitHub Actions roles
├── .github/workflows/        Plan, image, deploy and destroy pipelines
├── docker-compose.yaml       Local environment
└── .env.example              Variables for Compose
```

## Running it locally

You need Docker with Compose.

```bash
cp .env.example .env     # fill in the three values
docker compose up --build
```

Then open http://localhost:8080. Compose also starts PostgreSQL and ElasticMQ (a local SQS). The API and worker wait for Postgres to pass its healthcheck before they start. `docker compose down -v` stops everything and deletes the database volume.

## Docker images

- The API and worker use a multi-stage build. The first stage runs `npm ci` from the committed `package-lock.json`, and the final stage only copies `node_modules` and the app file. npm itself is removed from the final image since it's only needed for the install.
- Base image tags are pinned, and each build runs `apk upgrade` to pick up OS security fixes.
- The API and worker run as the `node` user, and the frontend uses the unprivileged nginx image on port 8080.
- Images are scanned with Trivy before they're pushed. A fixable HIGH or CRITICAL vulnerability fails the pipeline, so the image never gets to ECR.
- No secrets in the images. Locally they come from `.env`, and on AWS ECS reads the database password from Secrets Manager when the task starts.

## Infrastructure

- Two public and two private subnets across two availability zones, with one NAT gateway.
- The Fargate tasks and the database are in the private subnets. Only the load balancer is public.
- Security groups: the ALB allows 80 and 443 from anywhere, the tasks only accept traffic from the ALB, and the database only accepts 5432 from the tasks.
- Each service has its own task role. The API can only send to SQS, and the worker can only receive and delete.
- The HTTPS listener uses a TLS 1.2+ policy and drops invalid headers.
- The database password is created and stored by RDS (`manage_master_user_password`), so it never appears in Terraform state.
- Every ECS service has the deployment circuit breaker on, so a bad deploy rolls back. Terraform waits for the services to be stable, so a failed deploy also fails the pipeline.
- State is in S3 with native locking (`use_lockfile`). The bucket has versioning, blocks public access and has `prevent_destroy`.
- ECR tags are immutable, so a commit SHA always means the same image.
- Every resource gets Project, Environment, Owner and ManagedBy tags through `default_tags`.

### Deploying your own copy

1. You need an AWS account and credentials for the first manual steps.
2. You need a domain with a public Route 53 hosted zone. If the domain is registered somewhere else, add NS records there that point the subdomain to Route 53.
3. Change the state bucket name in `infra/terraform.tf` and `bootstrap/main.tf` (bucket names are global).
4. Apply `bootstrap/`. It creates the state bucket, the ECR repositories and two GitHub Actions roles (deploy and read-only plan). It expects the GitHub OIDC provider to already exist in the account, so create it first if you don't have one, and change the repository in the trust policies to yours.
5. In the GitHub repository, add three Actions variables: `AWS_ROLE_ARN`, `AWS_PLAN_ROLE_ARN` and `DOMAIN_NAME`. Create an environment called `production` with a required reviewer. That's the approval step for deploys.

## Pipelines

All pipelines log in to AWS with OIDC, so there are no access keys in GitHub. Plans use a read-only role that any branch can use. Changes use a deploy role that only `main` and the `production` environment can use.

| Pipeline | When it runs | What it does |
|---|---|---|
| Plan and validate | Pull request, push to `feature/**`, or manually | `terraform fmt`, `validate`, `tflint`, a Trivy scan, then `terraform plan` |
| Image build and push | Push to `main` that changes `app/**`, or manually | Builds the three images, scans them with Trivy and pushes them to ECR tagged with the commit SHA |
| Deploy | After a successful image build | `terraform plan` with the new image tag, waits for approval on `production`, then `terraform apply` |
| Destroy | Manually | You type `destroy` to confirm, approve on `production`, then it runs `terraform destroy` |

The deploy pipeline gets the commit SHA from the image pipeline and passes it to Terraform as `image_tag`, so what's running always matches a commit. Deploy and destroy share a `concurrency` group, so two applies can't run at the same time.

## Decisions and trade-offs

- ECR lives in `bootstrap/` because the repositories have to exist before the first image push. I first created them in the image pipeline with `terraform apply -target`, but that skipped the approval step.
- The deploy role has broad permissions like `iam:*` and `ec2:*`. Only `main` and `production` can use it, but in a real setup I'd scope it to specific resources.
- The Trivy scan on the Terraform code only reports (`exit-code: 0`). The image scan blocks.
- One NAT gateway to save money. Production would want one per availability zone.
- RDS is a single-AZ `db.t3.micro` with the default 1-day backups and no final snapshot. Fine for a demo, not for real data.
- TLS ends at the load balancer. Traffic from the ALB to the tasks inside the VPC is plain HTTP, and the app doesn't verify the database's SSL certificate.
- The worker has no health check because it isn't behind the load balancer. If it hangs without crashing, ECS won't replace it.
- Health checks need 5 passes 30 seconds apart, so a new task takes about 2.5 minutes to count as healthy. It makes deploys slower than they need to be.
- `bootstrap/` (the state bucket, ECR repositories and GitHub roles) is applied by hand from my machine, because the pipelines need those to exist before they can run. That means changes to it skip the plan review and approval, and its state is a local file. I'd move the state into S3 and give it its own approval-gated pipeline.
- Terraform-only changes don't start a deploy, because the deploy pipeline is triggered by the image pipeline.

## Problems I hit

- Moving ECR from `infra/` to `bootstrap/` nearly deleted my images. I used an `import` block in bootstrap and a `removed` block with `destroy = false` in infra. Before running anything I checked a destroy plan, and it still wanted to delete the repos, because `terraform destroy` ignores `removed` blocks. I ran `terraform state rm module.ecr` in infra instead, so only bootstrap owns them.
- RDS failed to create after I switched to the managed password, with `KMSKeyNotAccessibleFault`. CloudTrail showed `kms:DescribeKey` being denied for the deploy role. RDS now creates the secret itself and checks the KMS key with the caller's permissions, so I added `kms:DescribeKey` and `kms:CreateGrant` to the deploy role.

## What I'd do next

- A CloudWatch alarm on the age of the oldest message in the queue, to catch a stuck worker.
- Make the region a variable and use `for_each` for the subnets and task definitions.
- Pin GitHub Actions to commit SHAs and post the plan as a comment on pull requests.
- Start a deploy on Terraform-only changes too.

## Cost and cleanup

The NAT gateway, load balancer and RDS instance are billed by the hour, so destroy the stack when you're done. The easiest way is the **Destroy infrastructure** workflow in the Actions tab. From your own machine:

```bash
cd infra
terraform destroy -var="image_tag=x" -var="domain_name=your.domain.com"
```

`image_tag` has no default, so Terraform asks for it every time, but a destroy doesn't use it. If `domain_name` is in your `terraform.tfvars`, you can leave that one out.

Everything in `bootstrap/` (state bucket, ECR and the roles) stays, so the pipelines can deploy again later.

## Screenshots

### The app running on my domain

Running over HTTPS on `orderflow.maslamah.co.uk`. Orders go from PENDING to PROCESSING to COMPLETED as the worker picks them up from SQS.

<img width="2880" height="1800" alt="OrderFlow app running on orderflow.maslamah.co.uk with orders in different states" src="https://github.com/user-attachments/assets/0fa942ef-297e-4cae-952d-2f4a76c29429" />

### Deploy pipeline

Terraform plan, a manual approval on the `production` environment, then Terraform apply.

<img width="2878" height="1446" alt="Deploy pipeline run with Terraform Plan and Terraform Apply both succeeded after approval" src="https://github.com/user-attachments/assets/b29b0aa9-7e61-4e21-97e0-43a72dcb83d1" />
