# Architecture

This section provides a high-level overview of the architecture of the AAPB application, including its components and how they interact with each other.

## Deployment

The AAPB application is deployed on a Kubernetes cluster using Helm charts for package management and Argo CD for continuous deployment.

The following diagram illustrates the kubernetes architecture of a single AAPB instance:

![AAPB Instance Deployment Architecture](aapb-instance-deployment.svg)

For installation instructions, see the [Quickstart Guide](../tutorials/quickstart.md).

## GitOps
Deployments are managed using a GitOps strategy, with Argo CD Applications.

The following diagram illustrates the GitOps architecture of the [aapb-deploy repository](https://github.com/WGBH-MLA/aapb-deploy/):

![GitOps Architecture](gitops-architecture.svg)

## Production Ingress

Production traffic for `americanarchive.org` enters through a Traefik `IngressRoute` ([production/ingressroute.yaml](https://github.com/WGBH-MLA/aapb-deploy/blob/main/production/ingressroute.yaml)). The router with the highest `priority` that matches a request wins, and each router runs its own middleware chain before forwarding to the `aapb` Service, an `ExternalName` for `aapb-prod.wgbh-mla.org:443`.

Inside the CLAMS VPC that name is answered by a Route53 private hosted zone and resolves to an AWS PrivateLink endpoint, which reaches an internal NLB in the AAPB VPC and then the Rails/Apache origin (TLS passes through, so the origin certificate is still what Traefik validates). The two VPCs share the `10.0.0.0/16` range, which is why this uses PrivateLink instead of peering. See [PRIVATE-NETWORK.md](https://github.com/WGBH-MLA/aapb-deploy/blob/main/PRIVATE-NETWORK.md) and `terraform/network/`.

### Origin access

Since 2026-12-08 the origin (`aapb-production`, `i-08aa24c93d9a99334`) is reachable **only through the CLAMS cluster**:

- **Network:** its security group (`aapb-production-origin-instance`, created in `terraform/network/`) allows TCP 443 only from the two private NLB subnets (`10.0.3.0/24`, `10.0.4.0/24`). Ports 80, 22 and Solr 8983 are closed to the internet, so Traefik's Turnstile, rate limits and allowlists can no longer be bypassed. The default VPC security group it used before is shared with other resources and must not be edited.
- **Administration:** SSH and `scp` go through AWS Systems Manager Session Manager (instance profile `aapb-production-origin-ssm`), not a public port. See [Access the production origin](https://github.com/WGBH-MLA/AAPB2#access-the-production-origin) in the AAPB2 README.
- **Name resolution:** inside the CLAMS VPC `aapb-prod.wgbh-mla.org` resolves to the PrivateLink endpoint through the private hosted zone. The zone must always contain a record for that name, because a missing record returns NXDOMAIN instead of falling back to public DNS. To roll back the PrivateLink cutover, set `use_private_link = false` in `terraform/network/production.tfvars` and apply; never delete the record or the zone.
- **Rollback of the lockdown:** `aws ec2 modify-instance-attribute --instance-id i-08aa24c93d9a99334 --groups sg-00e7b2dbbe7d0301a` re-attaches the old default security group.

!!! warning "Origin certificate renewal"
    Traefik verifies the origin certificate for `aapb-prod.wgbh-mla.org`, which expires on **2027-03-01**. The only automated renewal on the origin is root's `/root/certbot.sh` cron (`1 1 1 * *`), which stops Apache and runs `certbot --standalone` over HTTP-01 on port 80. Port 80 is now closed, so that job fails, and each run takes the origin offline until certbot gives up. Replace the renewal method (for example DNS-01 through Route53) and retire the cron before 2027-01-01.

### Route selection

```mermaid
flowchart TD
    client(["Host: americanarchive.org"]) --> m100{"<strong>Priority 100</strong><br/>GBH IP Address?"}

    m100 -->|"yes"| c100["<strong>aapb-cache</strong>"] --> l100["<strong>private-ratelimit</strong><br/>50/s, burst 100"] --> svc
    m100 -->|"no"| m20{"<strong>Priority 20</strong><br/>/turnstile_challenge or /turnstile_verify?"}

    m20 -->|"yes"| l20["<strong>public-ratelimit</strong><br/>10/s, burst 20"] --> svc
    m20 -->|"no"| m10{"<strong>Priority 10</strong><br/>/catalog*?"}

    m10 -->|"yes"| r10["<strong>catalog chain</strong><br/>(detailed below)"] --> svc
    m10 -->|"no"| r1["<strong>Priority 1</strong><br/>everything else"] --> c1["<strong>aapb-cache</strong>"] --> l20

    svc["service: <strong>aapb</strong>"]
```

The priority 20 route has no `human-id` middleware. The Turnstile challenge and its static assets must stay reachable without a verified cookie, or visitors would be redirected in a loop.

### `/catalog` middleware chain

Middlewares run top to bottom. `human-id` runs before `aapb-cache` so that the challenge redirect is never cached.

```mermaid
flowchart TD
    in(["<strong>/catalog*</strong>"]) --> rlp["<strong>rate-limited-page</strong><br/>replaces any 429 body with the /429 page"]
    rlp --> hid["<strong>human-id</strong><br/>forwardAuth"]

    hid -->|"no valid cookie"| redirect(["302 to /turnstile_challenge"])
    hid <-.->|"<strong>GET /turnstile_check</strong><br/>sends Cookie, returns X-Aapb-Human-Id"| check[("aapb-prod.wgbh-mla.org")]
    hid -->|"200 with X-Aapb-Human-Id"| human

    subgraph human["<strong>Human Ratelimits</strong><br/>keyed on X-Aapb-Human-Id"]
        direction TB
        h1["3/5s, burst 5"] --> h2["10/1m, burst 15"] --> h3["20/5m, burst 30"] --> h4["60/1h, burst 80"] --> h5["180/24h, burst 120"]
    end

    human --> ip

    subgraph ip["<strong>Global ratelimits</strong><br/>Combined /catalog traffic"]
        direction TB
        g1["4/1s, burst 16"] --> g2["8/3s, burst 32"] --> g3["16/10s, burst 48"] --> g4["30/30s, burst 120"] --> g5["100/2m, burst 300"] --> g6["150/5m, burst 400"]
    end

    ip --> cache["aapb-cache"] --> svc["Service aapb"]

    human -.->|"limit exceeded"| tooMany(["429 Too Many Requests"])
    ip -.->|"limit exceeded"| tooMany
    tooMany -.->|"body replaced via rate-limited-page"| rlp
```

### Where things are defined

| Resource | File |
|---|---|
| `IngressRoute` | [production/ingressroute.yaml](https://github.com/WGBH-MLA/aapb-deploy/blob/main/production/ingressroute.yaml) |
| `rate-limited-page`, `human-id`, `human-id-ratelimit-*` | [production/human-ratelimits.yaml](https://github.com/WGBH-MLA/aapb-deploy/blob/main/production/human-ratelimits.yaml) |
| `private-ratelimit`, `public-ratelimit`, `global-ratelimit-*` | [production/site-ratelimits.yaml](https://github.com/WGBH-MLA/aapb-deploy/blob/main/production/site-ratelimits.yaml) |
| `aapb-cache` | Defined in the cluster only, not in this repository |
