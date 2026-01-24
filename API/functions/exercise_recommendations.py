"""
Exercise recommendation utilities for suggesting exercises by movement type.
"""

def get_recommended_exercises_by_movement_type(movement_type: str, count: int = 5) -> list:
    """
    Get a list of recommended exercises for a specific movement type.

    Args:
        movement_type: One of "push", "pull", "legs", "core"
        count: Number of exercises to return (default: 5)

    Returns:
        List of exercise names for the specified movement type
    """
    # Curated exercise recommendations for each movement type
    # These are selected based on effectiveness and accessibility
    exercises_by_type = {
        "push": [
            "barbell bench press - medium grip",
            "barbell shoulder press",
            "incline dumbbell press",
            "dips - chest version",
            "overhead press",
            "push-ups",
            "dumbbell shoulder press",
            "incline barbell bench press - medium grip"
        ],
        "pull": [
            "barbell deadlift",
            "pull-up",
            "bent over barbell row",
            "lat pull-down",
            "seated cable rows",
            "dumbbell row",
            "barbell curl",
            "face pull"
        ],
        "legs": [
            "barbell squat",
            "leg press",
            "front barbell squat",
            "romanian deadlift",
            "barbell lunge",
            "leg curl",
            "leg extension",
            "seated calf raise"
        ],
        "core": [
            "ab crunch machine",
            "cable crunch",
            "plank",
            "hanging leg raise",
            "barbell ab rollout - on knees",
            "decline sit-up",
            "russian twist",
            "side plank"
        ]
    }

    # Return exercises for the requested movement type
    exercises = exercises_by_type.get(movement_type.lower(), [])
    return exercises[:count]


def get_missing_movement_types(training_split: list, lookback_days: int = 14) -> list:
    """
    Analyze training split to identify movement types that haven't been trained recently.

    Args:
        training_split: List of dicts with 'date' and 'movementTypes' keys
        lookback_days: Number of days to look back (default: 14)

    Returns:
        List of movement types that are missing or underrepresented
    """
    all_movement_types = {"push", "pull", "legs", "core"}
    trained_movement_types = set()

    # Collect all movement types that have been trained
    for entry in training_split:
        if "movementTypes" in entry:
            movement_types = entry["movementTypes"]
            if isinstance(movement_types, list):
                trained_movement_types.update(movement_types)

    # Find missing movement types
    missing = list(all_movement_types - trained_movement_types)
    return sorted(missing)  # Sort for consistency


def format_exercise_suggestions(missing_movement_types: list) -> str:
    """
    Format exercise suggestions for missing movement types as markdown.

    Args:
        missing_movement_types: List of movement types that are missing

    Returns:
        Formatted markdown string with exercise suggestions
    """
    if not missing_movement_types:
        return ""

    suggestions = []
    suggestions.append("\n**Missing Muscle Groups - Exercise Suggestions:**\n")

    for movement_type in missing_movement_types:
        exercises = get_recommended_exercises_by_movement_type(movement_type, count=5)
        if exercises:
            movement_type_title = movement_type.capitalize()
            suggestions.append(f"\n**{movement_type_title}:**")
            for exercise in exercises:
                suggestions.append(f"- {exercise.title()}")

    return "\n".join(suggestions)
