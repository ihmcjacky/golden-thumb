## Golden Thumb (goldenthumb.com.hk) — Production-Ready Static Site on AWS Lightsail with Nginx, HTTPS (Certbot), and Docker

### Table of Contents
- Section 1: Project Overview
- Section 1.1: Architecture Diagram
- Section 2: Tech Stack and Rationale
- Section 3: Certbot SSL Certificate Management
- Section 4: Nginx Configuration (app.conf) Deep Dive
- Section 5: AWS Lightsail Deployment
- Prerequisites
- How to Run Locally or on a Server
- Operational Notes and Tips

---

## Section 1: Project Overview
This repository contains the production infrastructure for Golden Thumb, a static marketing website for a local restaurant, deployed with a production-grade stack:
- Nginx as the public reverse proxy and static file server
- Let’s Encrypt (Certbot) for HTTPS certificates
- Automatic certificate renewal and graceful Nginx reloads
- Docker Compose to orchestrate services (frontend, API, certificates, and supporting containers)
- AWS Lightsail as the hosting platform, with a static public IP and firewall

The primary focus is DevOps/infrastructure engineering rather than web development. It demonstrates how to deliver a small, secure, and maintainable production deployment following best practices around TLS, reverse proxying, containerization, and cloud infrastructure.

Key technical achievements:
- End-to-end HTTPS with Let’s Encrypt (Certbot)
- Automatic certificate renewal (Certbot container) and periodic Nginx reloads
- Clear separation of concerns via Docker services and internal service discovery
- Nginx reverse proxy routing to subdomains and backend containers
- Production-ready deployment practices on AWS Lightsail

---

## Section 1.1: Architecture Diagram
We use a simple, explainable design. The diagram below captures public request flow, internal routing, and where certificates and webroot challenges live.

```mermaid
flowchart LR
  Client[Client Browser]
  Internet[(Internet)]
  LS[AWS Lightsail Static IP]
  Nginx[Nginx goldenthumbStatic Ports 80/443]
  Frontend[Frontend SPA service frontend]
  API[Backend API Loopback service loopback]
  DB[MongoDB service mongodb]
  Certbot[Certbot certbot-certs]
  Lets[Lets Encrypt]

  Client --> Internet --> LS --> Nginx
  Nginx -->|goldenthumb.com.hk via HTTPS| Static[Static HTML usr/share/nginx/html]
  Nginx -->|lck.goldenthumb.com.hk via HTTPS| Frontend
  Nginx -->|api.lck.goldenthumb.com.hk via HTTPS| API
  API --> DB

  subgraph Volumes
    subgraph CERTBOT_WEBROOT ["/var/www/certbot"]
      ACME[ACME Webroot]
    end
    subgraph LETSENCRYPT ["/etc/letsencrypt"]
      Certs[Live Certs]
    end
  end

  Certbot <-->|renewal| Lets
  Certbot -. mounts .-> ACME
  Certbot -. mounts .-> Certs
  Nginx -. reads .-> Certs
  Nginx -. serves .-> ACME
```

<!-- PNG rendition (generated from architecture.mmd):

![Architecture Diagram](./architecture.png) -->


Why Mermaid?
- It’s text-based, lives with your code, diffable in PRs, and renders on GitHub.

---

## Section 2: Tech Stack and Rationale
- Nginx (nginx:alpine)
  - Mature, high-performance reverse proxy and static server
  - Simple config for redirects, TLS, and proxying to Docker services via upstreams
- Certbot + Let’s Encrypt
  - Free, automated certificates with industry-standard security
  - Webroot challenge integrates cleanly with Nginx and Docker volumes
- Docker Compose
  - Declarative, versioned orchestration
  - Docker DNS service discovery lets Nginx reference containers by name (e.g., frontend, loopback)
- AWS Lightsail
  - Cost-effective, simpler operational surface for small sites
  - Easy static IP, firewall, snapshots; perfect for a demo-grade but production-ready setup
- MongoDB / Loopback backend (optional components in this stack)
  - Demonstrates full-stack routing and isolation behind Nginx
  - Showcases ability to integrate an API and persistence layer while keeping public exposure tight

Why these choices?
- The goal is to demonstrate DevOps excellence: secure TLS, simple and auditable infra-as-code, containerized services, and a clean reverse-proxy edge. This stack is approachable, repeatable, and production-credible for small businesses.

---

## Section 3: Certbot SSL Certificate Management

### Why HTTPS and Certbot
- HTTPS is essential in production: confidentiality, integrity, SEO, and user trust.
- Certbot automates issuance and renewal of Let’s Encrypt certificates.

### How it’s set up in this project
Two paths are mounted into both Nginx and Certbot:
- ACME HTTP-01 challenge webroot: ./app/certbot/www → /var/www/certbot
- Let’s Encrypt cert storage: ./certbot/conf → /etc/letsencrypt

Nginx serves the ACME challenge path directly. Certbot runs on a renewal loop (every 12 hours), and Nginx reloads (every 6 hours) so renewed certs are picked up automatically without downtime.

Compose services (src/goldenthumb/docker-compose-aws-prod.yml):
- goldenthumbStatic (Nginx) mounts /var/www/certbot and /etc/letsencrypt; runs a loop that reloads Nginx
- certbot runs `certbot renew` every 12 hours

Initial certificate issuance (one-time):
1) Ensure DNS for goldenthumb.com.hk, www.goldenthumb.com.hk, lck.goldenthumb.com.hk, and api.lck.goldenthumb.com.hk points to your server’s static IP.
2) Start Nginx and Certbot so the ACME challenge endpoint is reachable:
```bash
docker compose -f src/goldenthumb/docker-compose-aws-prod.yml up -d goldenthumbStatic certbot
```
3) Issue a certificate using the webroot method (matches Nginx challenge location):
```bash
docker compose -f src/goldenthumb/docker-compose-aws-prod.yml run --rm \
  certbot certonly --webroot \
  -w /var/www/certbot \
  -d goldenthumb.com.hk \
  -d www.goldenthumb.com.hk \
  -d lck.goldenthumb.com.hk \
  -d api.lck.goldenthumb.com.hk \
  --agree-tos --no-eff-email -m you@example.com
```
4) Reload Nginx to use the new certificates:
```bash
docker compose -f src/goldenthumb/docker-compose-aws-prod.yml restart goldenthumbStatic
```

Scripted option:
- A helper script exists: src/goldenthumb/init-letsencrypt.sh (downloads recommended TLS params, creates dummy cert, starts Nginx, deletes dummy cert, requests real cert, reloads Nginx).

Automatic renewal:
- certbot service runs `certbot renew` every 12h
- Nginx reloads every 6h to pick up renewed certs

---

## Section 4: Nginx Configuration (app.conf) Deep Dive
Location: src/goldenthumb/data/nginx/app.conf

High-level behavior:
- goldenthumb.com.hk: static site over HTTPS; HTTP → HTTPS redirect
- lck.goldenthumb.com.hk: reverse proxies to the “frontend” container (SPA-friendly routes)
- api.lck.goldenthumb.com.hk: reverse proxies to the “loopback” backend API container
- All server blocks expose the ACME challenge path

Key directives explained:
- upstream: Named group of backend servers. Here, it maps subdomains to Docker service names (`frontend`, `loopback`). Docker provides DNS to resolve these names.
- server: Virtual host config for a domain; can listen on 80 (HTTP) and/or 443 (HTTPS).
- location: URI matching block defining behavior (redirect, proxy, static). Includes prefix and regex forms (e.g., `location ~ ^/orders/*`).
- proxy_pass: Forwards the request to an upstream or URL; here it forwards to upstreams backed by Docker containers.

Concrete request examples (from the actual config):
- Example 1: http://goldenthumb.com.hk → 301 redirect to https://goldenthumb.com.hk
- Example 2: https://goldenthumb.com.hk → serves static content from /usr/share/nginx/html (mounted from ./app)
- Example 3: https://lck.goldenthumb.com.hk/admin and https://lck.goldenthumb.com.hk/orders/123 → proxies to the `frontend` container via upstream `lck.goldenthumb.com.hk`; `/admin` and `/orders/*` use `try_files $uri /index.html` for SPA deep links
- Example 4: https://api.lck.goldenthumb.com.hk/v1/orders → proxies to the `loopback` backend via upstream `api.lck.goldenthumb.com.hk`

Selected snippets:
```nginx
# HTTP → HTTPS redirect and ACME challenge on root domain
server {
    listen 80;
    server_name goldenthumb.com.hk;
    location / { return 301 https://$host$request_uri; }
    location /.well-known/acme-challenge/ { root /var/www/certbot; }
}
```
```nginx
# Static site over HTTPS
server {
    listen 443 ssl;
    server_name goldenthumb.com.hk;
    ssl_certificate /etc/letsencrypt/live/goldenthumb.com.hk/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/goldenthumb.com.hk/privkey.pem;
    include /etc/letsencrypt/options-ssl-nginx.conf;
    ssl_dhparam /etc/letsencrypt/ssl-dhparams.pem;
    root /usr/share/nginx/html;
}
```
```nginx
# Map subdomains to Docker services via upstreams
upstream lck.goldenthumb.com.hk { server frontend; }
upstream api.lck.goldenthumb.com.hk { server loopback; }
```
```nginx
# lck subdomain: proxy to frontend (SPA-aware)
server {
  server_name lck.goldenthumb.com.hk;
  listen 80; listen 443 ssl;
  location / { proxy_pass http://lck.goldenthumb.com.hk; }
  location /admin { proxy_pass http://lck.goldenthumb.com.hk; try_files $uri /index.html; }
  location ~ ^/orders/* { proxy_pass http://lck.goldenthumb.com.hk; try_files $uri /index.html; }
  location /.well-known/acme-challenge/ { root /var/www/certbot; }
}
```
```nginx
# API subdomain: proxy to loopback backend
server {
  server_name api.lck.goldenthumb.com.hk;
  listen 80; listen 443 ssl;
  location / { proxy_pass http://api.lck.goldenthumb.com.hk; }
  location /.well-known/acme-challenge/ { root /var/www/certbot; }
}
```

Nginx ↔ Docker relationship and “loopback” integration:
- The goldenthumbStatic Nginx container depends on `frontend` and `loopback`
- Upstreams reference Docker service names; Docker’s DNS resolves them to the right containers
- Request flow: Client → Internet → Lightsail Static IP → Nginx (goldenthumbStatic) → frontend/loopback → Response

---

## Section 5: AWS Lightsail Deployment

Why Lightsail
- Cost-effective and straightforward for small production deployments
- Provides a static public IPv4, optional DNS, snapshots, and easy firewall management

Fresh instance setup (high level):
1) Provision a Linux Lightsail instance (Ubuntu LTS or Amazon Linux 2)
2) Attach a Static IP and assign it to the instance
3) Open firewall ports (Lightsail networking): allow TCP 80/443; if using FTP, allow TCP 21 and TCP 30000–30009; do NOT expose DB or internal app ports
4) Install Docker and Docker Compose v2
5) Clone this repo to the instance
6) Prepare environment vars (see src/goldenthumb/production.env); ensure DNS for goldenthumb.com.hk, lck.goldenthumb.com.hk, api.lck.goldenthumb.com.hk points to the Static IP
7) Bring up the stack:
```bash
docker compose -f src/goldenthumb/docker-compose-aws-prod.yml up -d
```
8) Perform initial Certbot issuance (Section 3), then verify HTTPS for all domains

DNS and Static IP
- Create A records for goldenthumb.com.hk, www.goldenthumb.com.hk, lck.goldenthumb.com.hk, api.lck.goldenthumb.com.hk → Lightsail Static IP (in Lightsail DNS or your external DNS provider)

Security
- Restrict inbound to 80/443 (and FTP ports only if required). Keep database and internal ports private.

---

## Prerequisites
- Domains: goldenthumb.com.hk (+ lck., api.lck.) pointing to your server
- Docker 20.10+ and Docker Compose v2
- Ability to set DNS records and Lightsail firewall rules
- Optional: AWS ECR access if pulling images from DOCKER_REGISTRY (see src/goldenthumb/production.env)

---

## How to Run Locally or on a Server
Start the production-like stack:
```bash
docker compose -f src/goldenthumb/docker-compose-aws-prod.yml up -d
```
Static site content:
- Files served at https://goldenthumb.com.hk are mounted from src/goldenthumb/app → /usr/share/nginx/html in Nginx

Logs:
```bash
docker compose -f src/goldenthumb/docker-compose-aws-prod.yml logs -f goldenthumbStatic
```
Restart Nginx after config changes:
```bash
docker compose -f src/goldenthumb/docker-compose-aws-prod.yml restart goldenthumbStatic
```

---

## Operational Notes and Tips
- Certificates: A single Let’s Encrypt lineage (goldenthumb.com.hk) should include SANs (Subjective Alternative Names) for www.goldenthumb.com.hk, lck.goldenthumb.com.hk, and api.lck.goldenthumb.com.hk
- SPA routing: `/admin` and `/orders/*` use `try_files` so deep links work on the lck subdomain
- Reverse proxy & DNS: Nginx upstreams reference Docker service names (`frontend`, `loopback`)
- Public exposure: Although some services map host ports (e.g., 32768/32769), rely on Nginx as the only public entry point and restrict inbound traffic at the Lightsail firewall
- Data & backups: MongoDB volume is included; protect and back it up (snapshots or external backups)


---

## Troubleshooting
Below are common issues and how to diagnose/fix them in this stack.

### Certbot certificate issuance failures
- DNS not pointing to this server yet
  - Symptom: certbot fails http-01 challenge; logs mention invalid response or wrong IP
  - Check: confirm A records for goldenthumb.com.hk, www.goldenthumb.com.hk, lck.goldenthumb.com.hk, api.lck.goldenthumb.com.hk point to your Lightsail static IP. Use dig/nslookup or an online DNS checker.
  - Remember DNS TTL and propagation time (can take minutes to hours depending on DNS provider).
- ACME challenge not served by Nginx
  - Symptom: hitting http://<domain>/.well-known/acme-challenge/<token> returns 404 or different content
  - Check inside the server: curl -H "Host: goldenthumb.com.hk" http://localhost/.well-known/acme-challenge/test; file must come from ./app/certbot/www
  - Ensure these volume mounts exist in docker-compose-aws-prod.yml:
    - ./app/certbot/www:/var/www/certbot
    - ./certbot/conf:/etc/letsencrypt
  - Ensure the Nginx location block exists in src/goldenthumb/data/nginx/app.conf:
    - location /.well-known/acme-challenge/ { root /var/www/certbot; }
- Rate limits
  - Symptom: certbot errors referencing Let’s Encrypt rate limits
  - Mitigation: set STAGING=1 when running src/goldenthumb/init-letsencrypt.sh to use the staging CA while testing
  - Retry later in production (STAGING=0) once config is verified
- Wrong domain set for the certificate
  - Ensure all desired SANs are passed: goldenthumb.com.hk, www.goldenthumb.com.hk, lck.goldenthumb.com.hk, api.lck.goldenthumb.com.hk

Useful commands:
- docker compose -f src/goldenthumb/docker-compose-aws-prod.yml logs -f certbot
- docker compose -f src/goldenthumb/docker-compose-aws-prod.yml exec goldenthumbStatic nginx -T | less  # dump full Nginx config

### Nginx configuration problems
- SSL paths not mounted or wrong lineage name
  - Symptom: Nginx fails to start or serve TLS; errors about missing fullchain.pem/privkey.pem
  - Check volumes in docker-compose-aws-prod.yml and certificate lineage directory under ./src/goldenthumb/certbot/conf/live/goldenthumb.com.hk
  - The server blocks reference: /etc/letsencrypt/live/goldenthumb.com.hk/fullchain.pem and privkey.pem (ensure the lineage matches)
- proxy_pass connectivity
  - Symptom: 502/504 errors when hitting lck.* or api.lck.* URLs
  - Upstreams in app.conf point to Docker service names:
    - upstream lck.goldenthumb.com.hk { server frontend; }
    - upstream api.lck.goldenthumb.com.hk { server loopback; }
  - Verify containers are healthy and service names match:
    - docker compose -f src/goldenthumb/docker-compose-aws-prod.yml ps
    - docker compose -f src/goldenthumb/docker-compose-aws-prod.yml logs -f frontend loopback
  - If you changed service names in compose, update the upstreams accordingly

### Docker Compose service startup issues
- Port conflicts
  - Symptom: compose up fails due to ports 80/443 already in use
  - Fix: stop other web servers on the host, or adjust published ports in compose (then update DNS/ingress accordingly)
- Missing directories/permissions
  - Ensure ./app/certbot/www exists and is writable; compose will mount it into Nginx and Certbot
  - Ensure ./certbot/conf exists to persist Let’s Encrypt data
- Crash loops
  - Check logs:
    - docker compose -f src/goldenthumb/docker-compose-aws-prod.yml logs -f goldenthumbStatic certbot frontend loopback
  - Restart selectively after fixing config:
    - docker compose -f src/goldenthumb/docker-compose-aws-prod.yml restart goldenthumbStatic

### AWS Lightsail firewall and DNS
- Firewall (Networking tab) must allow inbound TCP 80 and 443 from the internet. If you use the FTP service, allow 21 and 30000–30009.
- Bind a Static IP to the instance and use it for your DNS A records
- Verify DNS resolution from the instance (compare to public IP):
  - curl -s https://api.ipify.org
  - nslookup goldenthumb.com.hk (or dig)
- If using external DNS, ensure records are in that provider (not in Lightsail DNS) and TTL is reasonable

