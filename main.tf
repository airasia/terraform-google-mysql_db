terraform {
  required_version = ">= 1.3.0" # see https://releases.hashicorp.com/terraform/
  required_providers {
    google = {
      source  = "hashicorp/google"
      version = ">= 7.12.0, < 8.0.0"
    }
    google-beta = {
      source  = "hashicorp/google-beta"
      version = ">= 7.12.0, < 8.0.0"
    }
  }
}

locals {
  master_instance_name = (
    var.full_name_master_instance == "" ? format("mysql-%s-%s", var.name_master_instance, var.name_suffix) : var.full_name_master_instance
  )
  read_replica_name_suffix = var.enable_read_replica_name_suffix ? format("-%s-", var.name_read_replica) : ""
  master_authorized_networks = [
    for authorized_network in var.authorized_networks_master_instance : {
      name  = authorized_network.display_name
      value = authorized_network.cidr_block
    }
  ]
  default_region         = data.google_client_config.google_client.region
  region_master_instance = coalesce(var.region_master_instance, local.default_region)
  region_read_replica    = coalesce(var.region_read_replica, local.region_master_instance)
  zone_master_instance   = format("%s-%s", local.region_master_instance, var.zone_master_instance)
  zone_read_replica      = format("%s-%s", local.region_read_replica, var.zone_read_replica)
  secondary_zone_master_instance = (
    var.secondary_zone_master_instance == null ? null : format("%s-%s", local.region_master_instance, var.secondary_zone_master_instance)
  )
  read_replica_authorized_networks = [
    for authorized_network in var.authorized_networks_read_replica : {
      name  = authorized_network.display_name
      value = authorized_network.cidr_block
    }
  ]
  db_flags_master_instance = [for key, val in var.db_flags_master_instance : { name = key, value = val }]
  db_flags_read_replica    = [for key, val in var.db_flags_read_replica : { name = key, value = val }]
  backup_location          = var.backup_enabled ? coalesce(var.backup_location, local.region_master_instance) : null
  edition_master_instance = (
    var.edition != null ? var.edition : (
      startswith(var.instance_size_master_instance, "db-perf-optimized-") ? null : "ENTERPRISE"
  ))
  edition_read_replica = (
    var.edition != null ? var.edition : (
      startswith(var.instance_size_read_replica, "db-perf-optimized-") ? null : "ENTERPRISE"
  ))
}

data "google_client_config" "google_client" {}

resource "google_project_service" "compute_api" {
  service            = "compute.googleapis.com"
  disable_on_destroy = false
}

resource "google_project_service" "cloudsql_api" {
  service            = "sqladmin.googleapis.com"
  disable_on_destroy = false
}

module "google_mysql_db" {
  source                          = "GoogleCloudPlatform/sql-db/google//modules/mysql"
  version                         = "26.2.2"
  depends_on                      = [google_project_service.compute_api, google_project_service.cloudsql_api]
  deletion_protection             = var.deletion_protection_master_instance
  deletion_protection_enabled     = var.deletion_protection_master_instance
  project_id                      = data.google_client_config.google_client.project
  name                            = local.master_instance_name
  db_name                         = var.default_db_name
  db_collation                    = var.default_db_collation
  db_charset                      = var.default_db_charset
  database_version                = var.db_version
  region                          = local.region_master_instance
  zone                            = local.zone_master_instance
  secondary_zone                  = local.secondary_zone_master_instance
  availability_type               = var.highly_available ? "REGIONAL" : null
  tier                            = var.instance_size_master_instance
  edition                         = local.edition_master_instance
  disk_size                       = var.disk_size_gb_master_instance
  disk_autoresize                 = var.disk_auto_resize_master_instance
  disk_autoresize_limit           = var.disk_auto_resize_limit_master_instance
  disk_type                       = var.disk_type_master_instance
  create_timeout                  = var.db_timeout
  update_timeout                  = var.db_timeout
  delete_timeout                  = var.db_timeout
  user_name                       = var.root_user_name
  user_password                   = var.root_user_password
  user_host                       = var.root_user_host
  database_flags                  = local.db_flags_master_instance
  connector_enforcement           = var.connector_enforcement
  iam_users                       = var.iam_users
  user_labels                     = var.labels_master_instance
  additional_users                = var.additional_users
  additional_databases            = var.additional_databases
  maintenance_window_day          = var.maintenance_window.day_utc
  maintenance_window_hour         = var.maintenance_window.hour_utc
  maintenance_window_update_track = var.maintenance_window.update_track
  insights_config                 = var.insights_config
  ip_configuration = {
    authorized_networks                           = local.master_authorized_networks
    ipv4_enabled                                  = var.public_access_master_instance
    private_network                               = var.private_network
    ssl_mode                                      = var.ssl_mode_master_instance
    allocated_ip_range                            = var.allocated_ip_range
    enable_private_path_for_google_cloud_services = false
    psc_enabled                                   = var.psc_enabled
    psc_allowed_consumer_projects                 = var.psc_allowed_consumer_projects
  }

  # backup settings
  backup_configuration = {
    enabled                        = var.backup_enabled
    binary_log_enabled             = var.pit_recovery_enabled
    start_time                     = "00:05"
    location                       = local.backup_location
    transaction_log_retention_days = null
    retained_backups               = null
    retention_unit                 = null
  }

  # read replica settings
  read_replica_deletion_protection         = var.deletion_protection_read_replica
  read_replica_deletion_protection_enabled = var.deletion_protection_read_replica
  read_replica_name_suffix                 = local.read_replica_name_suffix
  read_replicas = [
    for array_index in range(var.read_replica_count) : {
      name    = var.enable_read_replica_name_suffix ? array_index : ""
      tier    = var.instance_size_read_replica
      edition = local.edition_read_replica
      zone    = local.zone_read_replica
      ip_configuration = {
        authorized_networks           = local.read_replica_authorized_networks
        ipv4_enabled                  = var.public_access_read_replica
        private_network               = var.private_network
        ssl_mode                      = var.ssl_mode_read_replica
        allocated_ip_range            = var.allocated_ip_range_read_replica
        psc_enabled                   = var.psc_enabled
        psc_allowed_consumer_projects = var.psc_allowed_consumer_projects
      }
      database_flags        = local.db_flags_read_replica
      disk_autoresize       = var.disk_auto_resize_read_replica
      disk_autoresize_limit = var.disk_autoresize_limit_read_replica
      disk_size             = var.disk_size_gb_read_replica
      disk_type             = var.disk_type_read_replica
      availability_type     = var.highly_available_read_replica ? "REGIONAL" : "ZONAL"
      user_labels           = var.labels_read_replica
      encryption_key_name   = var.encryption_key_name_read_replica
    }
  ]
}

resource "google_project_iam_member" "cloudsql_proxy_user" {
  for_each   = toset(var.sql_proxy_user_groups)
  project    = data.google_client_config.google_client.project
  role       = "roles/cloudsql.client" # see https://cloud.google.com/sql/docs/mysql/quickstart-proxy-test#before-you-begin
  member     = "group:${each.value}"
  depends_on = [google_project_service.compute_api, google_project_service.cloudsql_api]
}
