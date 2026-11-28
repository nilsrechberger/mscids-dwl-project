# Silver weather: hourly Open-Meteo values per weather point in an Iceberg
# table, built with Athena from the raw municipality_weather runs.
#
# The Lambda creates the table (src/silver/sql/weather_hourly_create.sql) and
# rebuilds the date range of each new or reloaded run (DELETE + INSERT). Runs
# are built one at a time, oldest manifest first, so a run loaded later wins
# where two runs cover the same day. It runs daily after the weather load and
# the Silver Ist-Daten build and picks up the backfill months as they arrive.
# Manual input: {"since": "2025-08-01", "until": "2025-08-31"}, {"max_runs": 1}
# or {"force": true} to rebuild after an SQL change.

resource "aws_sfn_state_machine" "silver_weather" {
  count    = var.lambda_image_uri == null ? 0 : 1
  name     = "${var.project_name}-${var.environment}-silver-weather"
  role_arn = aws_iam_role.step_functions[0].arn

  definition = jsonencode({
    Comment        = "Rebuild the Silver weather table for new or reloaded weather runs."
    TimeoutSeconds = 43200
    StartAt        = "PlanRuns"
    States = {
      PlanRuns = {
        Type     = "Task"
        Resource = "arn:aws:states:::lambda:invoke"
        Parameters = {
          FunctionName = aws_lambda_function.loader[0].arn
          Payload = {
            action    = "plan_silver_weather"
            "input.$" = "$"
          }
        }
        OutputPath = "$.Payload"
        Retry = [{
          ErrorEquals     = local.lambda_service_errors
          IntervalSeconds = 2
          MaxAttempts     = 3
          BackoffRate     = 2
        }]
        Next = "BuildRuns"
      }
      BuildRuns = {
        Type      = "Map"
        ItemsPath = "$.items"
        # One at a time: overlapping runs must be applied in order.
        MaxConcurrency = 1
        ItemSelector = {
          action     = "build_silver_weather"
          "dt.$"     = "$$.Map.Item.Value.dt"
          "run_id.$" = "$$.Map.Item.Value.run_id"
        }
        ItemProcessor = {
          ProcessorConfig = {
            Mode = "INLINE"
          }
          StartAt = "BuildRun"
          States = {
            BuildRun = {
              Type     = "Task"
              Resource = "arn:aws:states:::lambda:invoke"
              Parameters = {
                FunctionName = aws_lambda_function.loader[0].arn
                "Payload.$"  = "$"
              }
              OutputPath = "$.Payload"
              Retry = [
                {
                  ErrorEquals     = local.lambda_service_errors
                  IntervalSeconds = 2
                  MaxAttempts     = 3
                  BackoffRate     = 2
                },
                {
                  # Iceberg commit conflicts and transient Athena errors; a rebuild is idempotent.
                  ErrorEquals     = ["States.TaskFailed"]
                  IntervalSeconds = 30
                  MaxAttempts     = 2
                  BackoffRate     = 2
                }
              ]
              End = true
            }
          }
        }
        # The build markers in S3 are the record of what was built.
        ResultPath = null
        End        = true
      }
    }
  })

  tags = {
    Component = "orchestration"
  }
}

resource "aws_cloudwatch_event_rule" "daily_silver_weather" {
  count = var.eventbridge_schedule_enabled && var.lambda_image_uri != null ? 1 : 0

  name                = "${local.eventbridge_schedule_name_prefix}-silver-weather"
  description         = "Daily Silver weather build (new daily run and arrived backfill months)."
  schedule_expression = var.silver_weather_schedule_expression
  state               = "ENABLED"
}

resource "aws_cloudwatch_event_target" "daily_silver_weather" {
  count = var.eventbridge_schedule_enabled && var.lambda_image_uri != null ? 1 : 0

  rule     = aws_cloudwatch_event_rule.daily_silver_weather[0].name
  arn      = aws_sfn_state_machine.silver_weather[0].arn
  role_arn = aws_iam_role.eventbridge_step_functions[0].arn
  input    = jsonencode({})
}
