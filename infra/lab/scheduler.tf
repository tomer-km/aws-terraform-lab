# ---------------------------------------------------------------------------
# Free tier guardrail 3: stop every lab instance each evening.
#
# Legacy free tier: 750 instance hours a month in total, across all instances.
# Two instances running all month use about 1,460, so the nightly stop keeps a
# forgotten lab from going over. On the newer free plan every hour draws down
# your credits, so the same logic applies.
#
# EventBridge Scheduler calls the EC2 API directly through a "universal
# target" (any AWS SDK action), so no Lambda function is needed. Scheduler's
# free tier is 14 million invocations a month.
#
# Start the lab again with the "lab-power" workflow or:
#   aws ec2 start-instances --instance-ids <ids from terraform output>
# ---------------------------------------------------------------------------

resource "aws_scheduler_schedule" "nightly_stop" {
  count = var.nightly_stop_enabled ? 1 : 0

  name                         = "${var.project}-nightly-stop"
  description                  = "Stops the freelab instances every evening"
  schedule_expression          = var.nightly_stop_cron
  schedule_expression_timezone = var.schedule_timezone

  flexible_time_window {
    mode = "OFF"
  }

  target {
    arn      = "arn:${local.partition}:scheduler:::aws-sdk:ec2:stopInstances"
    role_arn = aws_iam_role.scheduler[0].arn
    input    = jsonencode({ InstanceIds = values(local.monitored_instances) })

    retry_policy {
      maximum_retry_attempts       = 3
      maximum_event_age_in_seconds = 3600
    }
  }
}
