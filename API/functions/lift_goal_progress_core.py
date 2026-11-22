"""Judge today's sets for an exercise against its goal, adjusting the goal when
the lifter clearly isn't going to hit it.

A goal of "S sets of R reps at W" needs S sets that each have at least R reps
at a weight of at least W. Sets below the goal weight (warm-ups) or short of
the goal reps don't count toward it.

When the lifter's latest working set misses the goal — fewer reps than the
goal, or a deliberately lighter working weight — repeating the original goal
("you have 3 sets remaining") is wrong: those sets will never count. Instead
the goal is adjusted to what the lifter is actually doing (their latest
weight and reps, never more than the original goal), and the sets remaining
are counted against that adjusted goal. The total set count stays the same:
a lifter who is already missing reps shouldn't be told to do extra sets.

This is deterministic (no LLM) so the Siri reply stays fast, and it lives on
the server so the rules can change without an app release. All values are
language-neutral numbers and codes; the app builds the localized sentence.

Weights can be in either unit: the goal and the lifts only need to be in the
same unit, since every comparison here is relative.
"""
from __future__ import annotations

from typing import Literal

from pydantic import BaseModel, Field

from utils import unwrap_protobuf_wrappers

Status = Literal["met", "exceeded", "not_met"]
# Why the goal was adjusted. Language-neutral codes for the client / analytics.
AdjustmentReason = Literal["reps_short", "lighter_weight", "lighter_weight_reps_short"]


class Constants:
    # Weights within this fraction of a target count as equal to it, so lb/kg
    # conversion rounding (e.g. 184.9 lb for a 185 lb goal) is neither a miss
    # nor "heavier". Matches GoalProgress.swift.
    WEIGHT_TOLERANCE = 0.01
    # A lighter set only counts as a deliberate working weight (rather than a
    # warm-up) when it's at least this fraction of the goal weight...
    WORKING_WEIGHT_MIN_FRACTION = 0.6
    # ...and the lifter has done at least this many sets at that weight today.
    # Warm-ups ramp up a set at a time, so repeating a weight is the signal the
    # lifter has settled on it. One light set alone is not "clearly" off-goal.
    WORKING_WEIGHT_MIN_SETS = 2


class Goal(BaseModel):
    weight: float = Field(ge=0)
    reps: int = Field(ge=0)
    sets: int = Field(ge=0)

    @property
    def is_bodyweight(self) -> bool:
        return self.weight == 0


class LiftSet(BaseModel):
    weight: float = Field(ge=0)
    reps: int = Field(ge=0)
    sets: int = Field(ge=0)


class GoalProgressResult(BaseModel):
    """Field names match the iOS wire contract."""
    status: Status
    # Sets of `goal` still to do; 0 once it is met.
    setsRemaining: int
    # Sets done today that meet `goal`.
    countingSets: int
    # The goal the lifter is judged against: the original goal, or the adjusted
    # one when `adjusted` is true.
    goal: Goal
    adjusted: bool = False
    adjustmentReason: AdjustmentReason | None = None


def _at_least(weight: float, target: float) -> bool:
    return weight >= target * (1 - Constants.WEIGHT_TOLERANCE)


def _same_weight(a: float, b: float) -> bool:
    return abs(a - b) <= max(a, b) * Constants.WEIGHT_TOLERANCE


def _judge(goal: Goal, lifts: list[LiftSet]) -> tuple[Status, int, int]:
    """(status, counting sets, sets remaining) of `lifts` against `goal`."""
    counting = [
        lift for lift in lifts
        if lift.reps >= goal.reps and (goal.is_bodyweight or _at_least(lift.weight, goal.weight))
    ]
    counting_sets = sum(lift.sets for lift in counting)
    remaining = max(0, goal.sets - counting_sets)

    heavier = goal.weight * (1 + Constants.WEIGHT_TOLERANCE)
    if counting_sets < goal.sets:
        status: Status = "not_met"
    elif (
        counting_sets > goal.sets
        or any(lift.reps > goal.reps for lift in counting)
        or (not goal.is_bodyweight and any(lift.weight > heavier for lift in counting))
    ):
        status = "exceeded"
    else:
        status = "met"
    return status, counting_sets, remaining


def _is_working_set(latest: LiftSet, goal: Goal, lifts: list[LiftSet]) -> bool:
    """Whether the latest set is a working set (as opposed to a warm-up)."""
    if goal.is_bodyweight or _at_least(latest.weight, goal.weight):
        return True
    if latest.weight < goal.weight * Constants.WORKING_WEIGHT_MIN_FRACTION:
        return False
    sets_at_weight = sum(lift.sets for lift in lifts if _same_weight(lift.weight, latest.weight))
    return sets_at_weight >= Constants.WORKING_WEIGHT_MIN_SETS


def _adjustment_reason(latest: LiftSet, goal: Goal) -> AdjustmentReason:
    lighter = not goal.is_bodyweight and not _at_least(latest.weight, goal.weight)
    short = latest.reps < goal.reps
    if lighter and short:
        return "lighter_weight_reps_short"
    return "lighter_weight" if lighter else "reps_short"


def evaluate_goal_progress(goal: Goal, lifts: list[LiftSet]) -> GoalProgressResult:
    """Judge today's lifts (oldest first, including the one just recorded)."""
    status, counting_sets, remaining = _judge(goal, lifts)
    original = GoalProgressResult(
        status=status, setsRemaining=remaining, countingSets=counting_sets, goal=goal,
    )
    if status != "not_met" or not lifts:
        return original

    latest = lifts[-1]
    meets_goal = latest.reps >= goal.reps and (goal.is_bodyweight or _at_least(latest.weight, goal.weight))
    if meets_goal or latest.reps <= 0 or not _is_working_set(latest, goal, lifts):
        return original

    adjusted_goal = Goal(
        weight=0 if goal.is_bodyweight else min(goal.weight, latest.weight),
        reps=min(goal.reps, latest.reps),
        sets=goal.sets,
    )
    if adjusted_goal == goal:
        return original

    adjusted_status, adjusted_counting, adjusted_remaining = _judge(adjusted_goal, lifts)
    return GoalProgressResult(
        # "Exceeded" a goal that was lowered for you isn't something to celebrate
        status="not_met" if adjusted_status == "not_met" else "met",
        setsRemaining=adjusted_remaining,
        countingSets=adjusted_counting,
        goal=adjusted_goal,
        adjusted=True,
        adjustmentReason=_adjustment_reason(latest, goal),
    )


def evaluate_goal_progress_payload(goal_raw: object, lifts_raw: object) -> GoalProgressResult:
    """`evaluate_goal_progress` on raw request data.

    The iOS SDK can send integers as protobuf wrappers, so the payload is
    unwrapped before validation. Raises `pydantic.ValidationError` (or
    `TypeError` for a non-list `lifts_raw`) on bad input.
    """
    goal = Goal.model_validate(unwrap_protobuf_wrappers(goal_raw))
    lifts_unwrapped = unwrap_protobuf_wrappers(lifts_raw)
    if not isinstance(lifts_unwrapped, list):
        raise TypeError("lifts must be a list")
    lifts = [LiftSet.model_validate(lift) for lift in lifts_unwrapped]
    return evaluate_goal_progress(goal, lifts)
