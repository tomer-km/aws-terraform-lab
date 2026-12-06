# ---------------------------------------------------------------------------
# Monitoring: logs, one custom metric, alarms and an email topic.
#
# Always-free CloudWatch allowance: 10 custom metrics, 10 alarms (standard
# resolution), 5 GB of log ingestion and storage, and basic 5-minute EC2
# metrics. This file uses 1 custom metric and at most 7 alarms.
# ---------------------------------------------------------------------------

resource "aws_cloudwatch_log_group" "web" {
  #checkov:skip=CKV_AWS_158:A customer managed KMS key costs money. CloudWatch Logs encrypts at rest by default.
  #checkov:skip=CKV_AWS_338:One year of retention would eat into the 5 GB free allowance.
  name              = "/${var.project}/web"
  retention_in_days = var.log_retention_days
}

# Logs to metrics: the web tier writes one JSON line per request, so a JSON
# filter pattern can count server errors without any code changes.
resource "aws_cloudwatch_log_metric_filter" "web_5xx" {
  name           = "${var.project}-web-5xx"
  log_group_name = aws_cloudwatch_log_group.web.name
  pattern        = "{ $.status >= 500 }"

  metric_transformation {
    name      = "Http5xx"
    namespace = "${var.project}/web"
    value     = "1"
    # Report 0 when nothing matches, so the graph shows zero instead of gaps.
    default_value = "0"
    unit          = "Count"
  }
}

resource "aws_sns_topic" "alerts" {
  #checkov:skip=CKV_AWS_26:CloudWatch alarms can't publish to a topic encrypted with the AWS managed aws/sns key, and a customer managed key costs money.
  name = "${var.project}-alerts"
}

# AWS emails a confirmation link first. Alarms reach you only after you click it.
resource "aws_sns_topic_subscription" "email" {
  topic_arn = aws_sns_topic.alerts.arn
  protocol  = "email"
  endpoint  = var.alert_email
}

locals {
  monitored_instances = merge(
    { web = aws_instance.web.id },
    { for i, instance in aws_instance.api : "api-${i + 1}" => instance.id },
  )
}

# One alarm per instance: the instance or its host failed a status check.
resource "aws_cloudwatch_metric_alarm" "status_check" {
  for_each = local.monitored_instances

  alarm_name        = "${var.project}-${each.key}-status-check"
  alarm_description = "EC2 status check failing on ${each.key}."
  namespace         = "AWS/EC2"
  metric_name       = "StatusCheckFailed"
  dimensions = {
    InstanceId = each.value
  }
  statistic           = "Maximum"
  period              = 300
  evaluation_periods  = 2
  comparison_operator = "GreaterThanOrEqualToThreshold"
  threshold           = 1
  # A stopped instance reports nothing. That's expected here (nightly stop),
  # so missing data must not raise an alarm.
  treat_missing_data = "notBreaching"
  alarm_actions      = [aws_sns_topic.alerts.arn]
  ok_actions         = [aws_sns_topic.alerts.arn]
}

resource "aws_cloudwatch_metric_alarm" "web_cpu" {
  alarm_name          = "${var.project}-web-cpu-high"
  alarm_description   = "Web instance CPU above 80% for 15 minutes."
  namespace           = "AWS/EC2"
  metric_name         = "CPUUtilization"
  dimensions          = { InstanceId = aws_instance.web.id }
  statistic           = "Average"
  period              = 300
  evaluation_periods  = 3
  comparison_operator = "GreaterThanThreshold"
  threshold           = 80
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.alerts.arn]
}

# Burstable instances in standard credit mode slow down to their baseline when
# the CPU credit balance hits zero. Alarm before that happens.
resource "aws_cloudwatch_metric_alarm" "web_cpu_credits" {
  count = local.burstable ? 1 : 0

  alarm_name          = "${var.project}-web-cpu-credits-low"
  alarm_description   = "Web instance is running out of CPU credits and will be throttled to its baseline."
  namespace           = "AWS/EC2"
  metric_name         = "CPUCreditBalance"
  dimensions          = { InstanceId = aws_instance.web.id }
  statistic           = "Minimum"
  period              = 300
  evaluation_periods  = 3
  comparison_operator = "LessThanThreshold"
  threshold           = 10
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.alerts.arn]
}

resource "aws_cloudwatch_metric_alarm" "web_5xx" {
  alarm_name          = "${var.project}-web-5xx"
  alarm_description   = "Web tier returned 5 or more server errors in 5 minutes."
  namespace           = aws_cloudwatch_log_metric_filter.web_5xx.metric_transformation[0].namespace
  metric_name         = aws_cloudwatch_log_metric_filter.web_5xx.metric_transformation[0].name
  statistic           = "Sum"
  period              = 300
  evaluation_periods  = 1
  comparison_operator = "GreaterThanOrEqualToThreshold"
  threshold           = 5
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.alerts.arn]
  ok_actions          = [aws_sns_topic.alerts.arn]
}
