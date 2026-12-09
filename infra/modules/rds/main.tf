resource "aws_db_instance" "postgres" {
  identifier                  = "orderflow-db"
  allocated_storage           = 20
  engine                      = "postgres"
  engine_version              = "15"
  instance_class              = "db.t3.micro"
  skip_final_snapshot         = true
  storage_encrypted           = true
  publicly_accessible         = false
  db_name                     = "orderflow"
  username                    = "orderflow_admin"
  manage_master_user_password = true
  db_subnet_group_name        = var.db_subnet_group_name
  vpc_security_group_ids      = [var.db_security_group_id]
}
