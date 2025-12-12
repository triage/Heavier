Weightlifting
Progressive overload
Recommend my daily goal based on previous lifts
Analyze and respond in JSON: {{ weight, reps, sets, exercise, reason }}
---
Example:
=====
[{
  weight: 200,
  sets: 3,
  reps: 7,
  exercise: "squat",
  date: "2025-11-25"
},
,{
  weight: 200,
  sets: 3,
  reps: 8,
  exercise: "squat",
  date: "2025-12-01"
},
{
  weight: 205,
  sets: 3,
  reps: 8,
  exercise: "squat",
  date: "2025-12-04"
}]
=====
Result: {{ weight: 210, sets: 3, reps: 8, reason: "I suggest you add 5 pounds" }
---
Input below:
{
  weight: 150,
  sets: 4,
  reps: 10,
  exercise: "bench press",
  date: "2025-12-02"
},
{
  weight: 150,
  sets: 4,
  reps: 11,
  exercise: "bench press",
  date: "2025-12-05"
}

