resource "aws_vpc" "main" {
  cidr_block = "10.20.0.0/16"
  tags       = merge(local.tags, { Name = "${var.project_name}-vpc" })
}

resource "aws_subnet" "private" {
  for_each          = { a = "us-east-1a", b = "us-east-1b" }
  vpc_id            = aws_vpc.main.id
  availability_zone = each.value
  cidr_block        = each.key == "a" ? "10.20.1.0/24" : "10.20.2.0/24"
  tags              = merge(local.tags, { Name = "${var.project_name}-private-${each.key}" })
}

resource "aws_security_group" "app" {
  name        = "${var.project_name}-app"
  description = "Trafego interno entre os servicos OLX"
  vpc_id      = aws_vpc.main.id
  tags        = local.tags
}

# Um balanceador voltado à internet exige gateway de internet na VPC (regra que o emulador também aplica).
resource "aws_internet_gateway" "main" {
  vpc_id = aws_vpc.main.id
  tags   = local.tags
}

resource "aws_route_table" "main" {
  vpc_id = aws_vpc.main.id
  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.main.id
  }
  tags = local.tags
}

resource "aws_route_table_association" "main" {
  for_each       = aws_subnet.private
  subnet_id      = each.value.id
  route_table_id = aws_route_table.main.id
}
