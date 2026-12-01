# OpenSearch (projeção de leitura) e MSK (Kafka gerenciado). Ficam em arquivo próprio porque são os recursos
# mais pesados e os mais prováveis de não serem aceitos por um emulador: veja o README antes de aplicar.
resource "aws_opensearch_domain" "ads" {
  domain_name    = "olx-ads"
  engine_version = "OpenSearch_2.19"

  cluster_config {
    instance_type  = "t3.small.search"
    instance_count = 1
  }

  ebs_options {
    ebs_enabled = true
    volume_size = 10
  }

  tags = local.tags

  timeouts {
    update = "5m"
  }
}

resource "aws_msk_cluster" "kafka" {
  cluster_name           = "olx-kafka"
  kafka_version          = "3.7.x"
  number_of_broker_nodes = 2

  broker_node_group_info {
    instance_type   = "kafka.t3.small"
    client_subnets  = [for s in aws_subnet.private : s.id]
    security_groups = [aws_security_group.app.id]
    storage_info {
      ebs_storage_info {
        volume_size = 10
      }
    }
  }

  tags = local.tags

  # O emulador devolve client_broker = TLS_PLAINTEXT e ignora o valor pedido; na AWS real o padrão do provider é TLS.
  lifecycle {
    ignore_changes = [encryption_info]
  }

  timeouts {
    create = "5m"
    delete = "5m"
  }
}
