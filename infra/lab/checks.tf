# ---------------------------------------------------------------------------
# check blocks (Terraform 1.5+) report problems as warnings in plan and apply
# without blocking them. Use them for "you probably didn't mean this" cases;
# use variable validation or preconditions for hard rules.
# ---------------------------------------------------------------------------

check "free_tier_ebs" {
  assert {
    condition     = (var.api_instance_count + 1) * var.root_volume_gb <= 30
    error_message = "The instances' root volumes total ${(var.api_instance_count + 1) * var.root_volume_gb} GiB. The legacy free tier includes 30 GB of EBS storage."
  }
}

check "free_tier_instance_hours" {
  assert {
    condition     = var.nightly_stop_enabled
    error_message = "${var.api_instance_count + 1} instances running all month use about ${(var.api_instance_count + 1) * 730} hours. The legacy free tier includes 750 in total. Keep nightly_stop_enabled = true or stop the lab when you're done."
  }

  assert {
    condition     = var.api_instance_count == 1
    error_message = "${var.api_instance_count + 1} instances share the legacy free tier's 750 hours a month, about ${floor(750 / (var.api_instance_count + 1))} hours each. Stop the lab when you aren't using it."
  }
}

check "web_open_to_the_world" {
  assert {
    condition     = !contains(var.allowed_http_cidrs, "0.0.0.0/0")
    error_message = "The web instance accepts HTTP from anywhere. Fine for a lab; set allowed_http_cidrs to your own IP to lock it down."
  }
}
