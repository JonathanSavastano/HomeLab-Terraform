# HomeLab: k3s in Docker with Terraform and HTTPS

A small Kubernetes lab. A single-node [k3s](https://k3s.io) cluster runs inside Docker using [k3d](https://k3d.io). Terraform deploys an nginx Deployment, a Service, an Ingress, and a ConfigMap. [cert-manager](https://cert-manager.io) runs a private certificate authority and issues a wildcard certificate, so the site is served over HTTPS at a hostname. The nginx pods serve `site/index.html`, a page that documents the project, so the cluster serves its own documentation.

## What gets built

```
Browser (https://web-dep.<HOST-IP>.nip.io:8443)
   -> k3d load balancer (host 8443 -> port 443, host 8080 -> port 80)
   -> Traefik (k3s default ingress controller, serves the wildcard cert)
   -> Ingress "web-ingress" (matches the hostname)
   -> Service "web-dep" (port 80)
   -> 2 x nginx pods (serve index.html from a ConfigMap)
```

Terraform and kubectl reach the Kubernetes API through the same load balancer (port 6443).

cert-manager builds the certificate chain inside the cluster:

```
ClusterIssuer "selfsigned"
   -> Certificate "homelab-ca"        (the CA, stored in Secret homelab-ca-secret)
   -> ClusterIssuer "homelab-ca-issuer"
   -> Certificate "wildcard-lab"      (*.<HOST-IP>.nip.io, stored in Secret wildcard-lab-tls)
   -> Ingress tls block               (Traefik serves that Secret)
```

[nip.io](https://nip.io) is a public DNS service that resolves any name ending in an IP address to that IP, so no DNS server is needed.

## Repository layout

```
.
├── main.tf                # Provider, ConfigMap, Deployment, Service, Ingress
├── certs.yaml             # cert-manager issuers and certificates (applied with kubectl)
├── site/
│   └── index.html         # The page served by the cluster
├── .terraform.lock.hcl    # Provider version lock (committed)
├── .gitignore             # Ignores .terraform/, state files, keys, and the exported CA file
└── README.md
```

## Prerequisites

| Tool | Version used | Notes |
|---|---|---|
| Docker | Docker Desktop (WSL2 backend on Windows) | Engine must be running |
| k3d | 5.9.0 | Creates the cluster |
| kubectl | 1.36.1 | Inspects the cluster |
| Terraform | 1.17.3 | Manages the workload |
| cert-manager | 1.22.0 | Installed into the cluster by manifest |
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

## Configure the host address

The hostnames and the certificate contain the LAN address of the machine running Docker. This repository uses `192.168.0.12`. Before you start, replace it with your machine's address in:

- `main.tf`: the `host` in the Ingress rule and the `hosts` entry in its `tls` block
- `certs.yaml`: the `dnsNames` entry of the `wildcard-lab` Certificate

Give that machine a DHCP reservation on your router. If its address changes, the names and the certificate stop matching.

## Setup

### 1. Clone the repository

```bash
git clone <your-repo-url> homelab
cd homelab
```

### 2. Create the cluster

```bash
k3d cluster create HomeLabCluster -s 1 -a 0 \
  -p "8080:80@loadbalancer" \
  -p "8443:443@loadbalancer"
```

- `-s 1 -a 0` creates one server node and no agent nodes.
- The two `-p` flags map host ports 8080 and 8443 to ports 80 and 443 on the k3d load balancer, where Traefik receives web traffic. They bind on all interfaces, so other machines on your network can reach them. If they cannot, check the host firewall.

k3d writes the kubeconfig entry and switches your current context to `k3d-HomeLabCluster`. Confirm it:

```bash
k3d cluster list
kubectl config current-context
kubectl get nodes
```

To add the HTTPS port to a cluster that already exists without it, use `k3d cluster edit HomeLabCluster --port-add 8443:443@loadbalancer`. k3d replaces the load balancer container, so expect a few seconds of downtime. Nothing else is touched.

### 3. Install cert-manager and create the certificates

```bash
kubectl apply -f https://github.com/cert-manager/cert-manager/releases/download/v1.22.0/cert-manager.yaml
kubectl wait --for=condition=Available deployment --all -n cert-manager --timeout=120s
kubectl apply -f certs.yaml
```

Wait for the cert-manager pods to be `1/1` before applying `certs.yaml`. Applying it earlier fails with a `failed calling webhook` error. Then check that everything is ready:

```bash
kubectl get clusterissuer
kubectl get certificate -A
kubectl get secret wildcard-lab-tls
```

Both issuers and both certificates should show `READY True`. If one does not, `kubectl describe certificate NAME` shows the reason under Events.

### 4. Deploy with Terraform

```bash
terraform init
terraform validate
terraform plan
terraform apply
```

Read the plan before applying. It should create a ConfigMap, a Deployment, a Service, and an Ingress. The provider reads `~/.kube/config` and uses the `k3d-HomeLabCluster` context, as set in `main.tf`.

If the `wildcard-lab-tls` Secret does not exist yet, Terraform still succeeds, but Traefik answers with its own default certificate until the Secret appears.

### 5. Verify

```bash
kubectl get deploy,svc,ingress,pods
kubectl get secret homelab-ca-secret -n cert-manager -o jsonpath='{.data.ca\.crt}' | base64 -d > homelab-ca.crt

curl --cacert homelab-ca.crt \
  --resolve web-dep.192.168.0.12.nip.io:8443:127.0.0.1 \
  https://web-dep.192.168.0.12.nip.io:8443
```

You should get the project page with no `-k`. `--cacert` makes curl trust only your CA, and `--resolve` fakes DNS for one request so the test works on the host itself.

Requests to `localhost:8080` return a plain-text 404, because the Ingress only matches its hostname.

### 6. Trust the CA on your devices

A browser shows a padlock only if its device trusts your CA, and each device keeps its own list. Copy `homelab-ca.crt` to the device and install it as a trusted root.

**Windows** (PowerShell, no administrator rights needed, affects the current user):

```powershell
certutil -addstore -user Root "C:\path\to\homelab-ca.crt"
```

Run `wslpath -w ~/homelab/homelab-ca.crt` in WSL to get a Windows path to the file. Restart the browser afterward.

**Ubuntu** (system store, which covers `curl` and other command-line tools):

```bash
sudo cp homelab-ca.crt /usr/local/share/ca-certificates/homelab-ca.crt
sudo update-ca-certificates
```

Browsers on Linux usually keep their own stores, so import into the browser too:

- Chromium from the Snap store: `chrome://settings/certificates`, Authorities, Import, and tick the box to trust it for websites.
- Firefox: Settings, Privacy & Security, View Certificates, Authorities, Import, and tick "Trust this CA to identify websites".
- Chrome from a package: `sudo apt install libnss3-tools`, then `certutil -d sql:$HOME/.pki/nssdb -A -t "C,," -n homelab-ca -i homelab-ca.crt`.

Then open `https://web-dep.192.168.0.12.nip.io:8443`. If your router blocks public DNS answers that point to private addresses (DNS rebinding protection), the name will not resolve. Add `192.168.0.12  web-dep.192.168.0.12.nip.io` to the device's hosts file (`C:\Windows\System32\drivers\etc\hosts` on Windows, `/etc/hosts` on Linux).

## Updating the page

Edit `site/index.html`, then:

```bash
terraform apply
```

Kubernetes refreshes the mounted ConfigMap in running pods after about a minute. To force it immediately:

```bash
kubectl rollout restart deployment/web-dep
```

A ConfigMap holds about 1 MiB in total. For a larger site, build a custom nginx image, load it with `k3d image import <image>:<tag> -c HomeLabCluster`, set `image_pull_policy = "IfNotPresent"`, remove the volume and volume mount, and use a new tag for every change.

## Adding another site

Give it a Deployment, a Service, and an Ingress with its own host, for example `blog.192.168.0.12.nip.io`, and the same `secret_name = "wildcard-lab-tls"` in the `tls` block. The wildcard certificate already covers any single-label name under `192.168.0.12.nip.io`. It does not cover names with two labels in front, such as `a.b.192.168.0.12.nip.io`.

## Tear down

Remove only the workload (the cluster and certificates stay up):

```bash
terraform destroy
```

Remove the certificates and cert-manager:

```bash
kubectl delete -f certs.yaml
kubectl delete -f https://github.com/cert-manager/cert-manager/releases/download/v1.22.0/cert-manager.yaml
```

Remove everything, including the cluster:

```bash
terraform destroy
k3d cluster delete HomeLabCluster
```

If you rebuild the cluster, cert-manager creates a new CA, so you must install the new `homelab-ca.crt` on every device again.

## Troubleshooting

| Symptom | Likely cause | Fix |
|---|---|---|
| `docker version` cannot reach the API | Docker Desktop is not running | Start it and wait for the engine |
| docker not found in WSL | WSL integration is off | Docker Desktop, Settings, Resources, WSL integration |
| `curl` connection refused on 8080 or 8443 | Cluster created without that port mapping | Add it with `k3d cluster edit` or recreate the cluster |
| Plain-text 404 | No Ingress rule matches. Requests by IP or `localhost` do not match the host rule | Use the hostname, or `curl -H "Host: NAME"`; `kubectl get ingress` |
| 502 or 503 | No healthy pods behind the Service | `kubectl get endpoints web-dep` |
| Empty endpoints | Service selector does not match pod labels | `kubectl get pods --show-labels` |
| 403 or empty page | ConfigMap has no `index.html` key | `kubectl exec deploy/web-dep -- ls /usr/share/nginx/html` |
| Page does not update | Pods have not refreshed the mounted file | `kubectl rollout restart deployment/web-dep` |
| Hostname does not resolve | Router blocks public DNS answers that point to private IPs | Add a hosts-file entry on that device |
| Everything broke after a router change | The host's LAN address changed | Set a DHCP reservation, or update the address in `main.tf` and `certs.yaml` and re-issue |
| Browser warns about the certificate | That device does not trust the CA | Install `homelab-ca.crt` (setup step 6) |
| `curl` works but the browser warns | The browser keeps its own certificate store | Import the CA inside the browser (Firefox, Snap Chromium) |
| Padlock missing, text says security warnings are turned off | The browser remembers an earlier Proceed click | Reset warnings in the site panel, or use a private window |
| `self-signed certificate` from curl | Traefik is serving its default certificate | `kubectl get secret wildcard-lab-tls`; check the Ingress `tls` block |
| `failed calling webhook` on apply | cert-manager's webhook is not ready yet | Run the `kubectl wait` command, then retry |
| Certificate stays `READY False` | Issuer missing, or wrong `issuerRef` kind | `kubectl describe certificate NAME` and read Events |
| `Cluster already exists` | `create` was run twice | `k3d cluster start HomeLabCluster` |
| Terraform cannot connect | Wrong context or cluster stopped | `kubectl config get-contexts`; `k3d cluster start HomeLabCluster` |

## Notes

- Never commit Terraform state files. They can contain sensitive values, and `.gitignore` excludes them.
- Commit `.terraform.lock.hcl` so everyone uses the same provider version.
- The Kubernetes provider is pinned to `~> 3.6.0`.
- The CA's private key lives in the `homelab-ca-secret` Secret. Never commit it, export it, or paste it anywhere. `.gitignore` also excludes `*.key`, `*.pem`, and the exported `homelab-ca.crt`.
- Installing the CA as a trusted root lets it vouch for any website on that device. Install it only on devices you own.
- The cert-manager objects in `certs.yaml` are applied with kubectl, not Terraform.
- Names depend on nip.io and on one LAN address. This is a local lab setup with one node, no authentication, and no persistent storage.
