# HomeLab: k3s in Docker with Terraform

A small Kubernetes lab. A single-node [k3s](https://k3s.io) cluster runs inside Docker using [k3d](https://k3d.io), and Terraform deploys an nginx Deployment, a Service, and an Ingress. The nginx pods serve `site/index.html`, a page that documents the project, so the cluster serves its own documentation.

## What gets built

```
Browser (localhost:8080)
   -> k3d load balancer (host 8080 -> port 80)
   -> Traefik (k3s default ingress controller)
   -> Ingress "web-ingress"
   -> Service "web-dep" (port 80)
   -> 2 x nginx pods (serve index.html from a ConfigMap)
```

Terraform and kubectl reach the Kubernetes API through the same load balancer (port 6443).

## Repository layout

```
.
├── main.tf                # Provider, ConfigMap, Deployment, Service, Ingress
├── site/
│   └── index.html         # The page served by the cluster
├── .terraform.lock.hcl    # Provider version lock (committed)
├── .gitignore             # Ignores .terraform/ and state files
└── README.md
```

## Prerequisites

| Tool | Version used | Notes |
|---|---|---|
| Docker | Docker Desktop (WSL2 backend on Windows) | Engine must be running |
| k3d | 5.9.0 | Creates the cluster |
| kubectl | 1.36.1 | Inspects the cluster |
| Terraform | 1.17.3 | Manages the workload |
| Git | any recent | To clone the repo |

Older versions will probably work, but these are the ones this project was built with. On Windows, run everything from a WSL2 Linux shell and keep the project in your Linux home directory, not under `/mnt/c`.

Check the tools are installed:

```bash
docker version        # must print both Client and Server sections
docker run hello-world
k3d version
kubectl version --client
terraform version
```

## Setup

### 1. Clone the repository

```bash
git clone <your-repo-url> homelab
cd homelab
```

### 2. Create the cluster

```bash
k3d cluster create HomeLabCluster -s 1 -a 0 -p "8080:80@loadbalancer"
```

- `-s 1 -a 0` creates one server node and no agent nodes.
- `-p "8080:80@loadbalancer"` maps host port 8080 to port 80 on the k3d load balancer, where Traefik receives web traffic.

k3d writes the kubeconfig entry and switches your current context to `k3d-HomeLabCluster`. Confirm it:

```bash
k3d cluster list
kubectl config current-context
kubectl get nodes
```

The port mapping can only be set at creation time. If the cluster already exists without it, delete and recreate it (`k3d cluster delete HomeLabCluster`).

### 3. Deploy with Terraform

```bash
terraform init
terraform validate
terraform plan
terraform apply
```

Read the plan before applying. It should create a ConfigMap, a Deployment, a Service, and an Ingress. The provider reads `~/.kube/config` and uses the `k3d-HomeLabCluster` context, as set in `main.tf`.

### 4. Verify

```bash
kubectl get deploy,svc,ingress,pods
curl -i http://localhost:8080
```

You should get `200 OK` and the project page. You can also open <http://localhost:8080> in a browser.

## Updating the page

Edit `site/index.html`, then:

```bash
terraform apply
```

Kubernetes refreshes the mounted ConfigMap in running pods after about a minute. To force it immediately:

```bash
kubectl rollout restart deployment/web-dep
```

A ConfigMap holds about 1 MiB in total. For a larger site, build a custom nginx image, load it with `k3d image import <image>:<tag> -c HomeLabCluster`, set `image_pull_policy = "IfNotPresent"`, and use a new tag for every change.

## Tear down

Remove only the workload (the cluster stays up):

```bash
terraform destroy
```

Remove everything, including the cluster:

```bash
terraform destroy
k3d cluster delete HomeLabCluster
```

## Troubleshooting

| Symptom | Likely cause | Fix |
|---|---|---|
| `docker version` cannot reach the API | Docker Desktop is not running | Start it and wait for the engine |
| docker not found in WSL | WSL integration is off | Docker Desktop, Settings, Resources, WSL integration |
| `curl` connection refused on 8080 | Cluster created without the port mapping | Recreate the cluster with `-p "8080:80@loadbalancer"` |
| Plain-text 404 | No Ingress rule matches | `kubectl get ingress`; check `path` and `path_type` |
| 502 or 503 | No healthy pods behind the Service | `kubectl get endpoints web-dep` |
| Empty endpoints | Service selector does not match pod labels | `kubectl get pods --show-labels` |
| 403 or empty page | ConfigMap has no `index.html` key | `kubectl exec deploy/web-dep -- ls /usr/share/nginx/html` |
| Page does not update | Pods have not refreshed the mounted file | `kubectl rollout restart deployment/web-dep` |
| `Cluster already exists` | `create` was run twice | `k3d cluster start HomeLabCluster` |
| Terraform cannot connect | Wrong context or cluster stopped | `kubectl config get-contexts`; `k3d cluster start HomeLabCluster` |

## Notes

- Never commit Terraform state files. They can contain sensitive values, and `.gitignore` excludes them.
- Commit `.terraform.lock.hcl` so everyone uses the same provider version.
- The Kubernetes provider is pinned to `~> 3.6.0`.
- This is a local lab setup. It has no TLS, authentication, or persistent storage.
