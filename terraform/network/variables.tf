variable "environment" {
  description = "Environment name, used in resource names (e.g. production)"
  type        = string
}

variable "project_name" {
  description = "Prefix for resource names"
  type        = string
  default     = "aapb"
}

variable "aapb_vpc_id" {
  description = "VPC that holds the origin instance (the AAPB VPC)"
  type        = string
}

variable "clams_vpc_id" {
  description = "VPC that holds the CLAMS cluster nodes (gbh-archives-vpc). Its CIDR overlaps the AAPB VPC, which is why this uses PrivateLink instead of peering."
  type        = string
}

variable "origin_instance_id" {
  description = "EC2 instance that serves the origin. Registered behind the NLB on 443."
  type        = string
}

variable "origin_domain" {
  description = "Name Traefik uses to reach the origin. Must stay the name on the origin's TLS certificate."
  type        = string
  default     = "aapb-prod.wgbh-mla.org"
}

variable "public_origin_ip" {
  description = "Current public IP of the origin. The private zone answers with it until use_private_link is true, so creating the zone changes nothing."
  type        = string
}

variable "use_private_link" {
  description = "Cutover switch. false: the private zone returns the public IP. true: it returns the VPC endpoint. Flip back to roll back."
  type        = bool
  default     = false
}

variable "nlb_subnets" {
  description = "AZ => CIDR for the private NLB subnets in the AAPB VPC. Include every AZ where the CLAMS VPC has an endpoint subnet (nodes are in us-east-1b) and the origin's AZ (us-east-1c)."
  type        = map(string)
}

variable "clams_endpoint_subnet_ids" {
  description = "CLAMS VPC subnets for the interface endpoint's network interfaces, in AZs the NLB covers"
  type        = list(string)
}

variable "clams_client_cidrs" {
  description = "CIDRs of the CLAMS pods/nodes allowed to use the endpoint (node subnet; pods use node-subnet IPs)"
  type        = list(string)
}

variable "extra_origin_ingress" {
  description = "Additional inbound rules on the origin SG (e.g. SSH or Solr from GBH ranges). 443 from the NLB is always allowed."
  type = list(object({
    port        = number
    cidr        = string
    description = string
  }))
  default = []
}

variable "enable_flow_logs" {
  description = "Log all traffic on the origin's network interface to CloudWatch Logs, to see every direct caller before the lockdown"
  type        = bool
  default     = true
}

variable "flow_log_retention_days" {
  description = "CloudWatch Logs retention for the flow logs"
  type        = number
  default     = 30
}

variable "tags" {
  description = "Tags applied to every resource"
  type        = map(string)
  default = {
    ManagedBy = "OpenTofu"
    Project   = "AAPB"
  }
}
