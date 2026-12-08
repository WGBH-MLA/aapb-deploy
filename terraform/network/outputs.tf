output "endpoint_service_name" {
  description = "PrivateLink service name for the origin"
  value       = aws_vpc_endpoint_service.origin.service_name
}

output "endpoint_dns_name" {
  description = "Regional DNS name of the interface endpoint in the CLAMS VPC. Use it with curl --resolve from a pod to test before the cutover."
  value       = aws_vpc_endpoint.origin.dns_entry[0].dns_name
}

output "origin_security_group_id" {
  description = "Attach to the origin instance during the lockdown, replacing the default SG"
  value       = aws_security_group.origin.id
}

output "private_zone_id" {
  description = "Private hosted zone that holds the origin name for the CLAMS VPC"
  value       = aws_route53_zone.origin.zone_id
}

output "origin_instance_profile_name" {
  description = "Instance profile that lets SSM manage the origin. Attach with: aws ec2 associate-iam-instance-profile --instance-id <origin> --iam-instance-profile Name=<this>"
  value       = aws_iam_instance_profile.ssm.name
}

output "flow_log_group" {
  description = "CloudWatch Logs group with the origin's flow logs, if enabled"
  value       = try(aws_cloudwatch_log_group.flow[0].name, null)
}
