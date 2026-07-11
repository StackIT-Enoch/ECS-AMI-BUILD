# variable "cidr_vpc" {
#   description = "CIDR block for the VPC"
#   default     = "10.1.0.0/16"
# }
# variable "cidr_subnet" {
#   description = "CIDR block for the subnet"
#   default     = "10.1.0.0/24"
# }

variable "environment_tag" {
  description = "Environment tag"
  default     = "Automation"
}

variable "region" {
  description = "The region Terraform deploys your instance"
  default     = "us-east-1"
}

variable "vpc_id" {
  default = "vpc-0abd0d7b572ed19f6"
}

variable "subnets" {
  type = list(string)
  default = [
    "subnet-036118b0d306cf833",
    "subnet-03503680c728a9e55"
  ]
}

variable "PATH_TO_PUBLIC_KEY" {
  default = "ses_key.pub"
}

variable "ami_name" {
  default = "ami-ecs-stack-5"
}
