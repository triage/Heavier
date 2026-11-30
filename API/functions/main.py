from firebase_admin import initialize_app

import logfire
from pydantic_ai import Agent

# `send_to_logfire="if-token-present"` makes Logfire a no-op when LOGFIRE_TOKEN
# isn't set, so local dev and unset-secret deploys still work. When the token
# is configured (Firebase secret), every Agent.run_sync / run_stream becomes a
# span with model, tokens, prompt preview, and latency.
logfire.configure(send_to_logfire="if-token-present", service_name="heavier-functions")
Agent.instrument_all()

from exercise_add_name import exercise_add_name
from exercise_resolve_name import exercise_resolve_name
from exercise_resolve_name_v2 import exercise_resolve_name_v2
from exercise_name_correction_check import exercise_name_correction_check
from lift_resolve_params import lift_resolve_params
from lift_goal_progress import lift_goal_progress
from exercise_resolve_movement_type import exercise_resolve_movement_type
from exercise_resolve_muscles import exercise_resolve_muscles
from exercise_goal import exercise_goal
from workout_trends import workout_trends
from movement_type_recommendation import movement_type_recommendation
from workout_summary import workout_summary
from workout_summary_stream import workout_summary_stream
from workout_trends_stream import workout_trends_stream
from workout_progress_check import workout_progress_check
from workout_plan import workout_plan
from speech_parse_lifts import speech_parse_lifts
from history_analysis_submit import history_analysis_submit
from history_analysis_worker import history_analysis_worker
from year_review_submit import year_review_submit
from year_review_worker import year_review_worker
from push_token_register import push_token_register

initialize_app()
