# App Clip Metadata

This directory contains metadata for the Heavier App Clip, organized by locale.

## Structure

```
app_clip_metadata/
├── en-US/
│   └── subtitle.txt
├── de-DE/
│   └── subtitle.txt
├── es-ES/
│   └── subtitle.txt
├── fr-FR/
│   └── subtitle.txt
├── it/
│   └── subtitle.txt
├── ja/
│   └── subtitle.txt
├── ko/
│   └── subtitle.txt
├── pt-PT/
│   └── subtitle.txt
├── ro/
│   └── subtitle.txt
└── sv/
    └── subtitle.txt
```

## Subtitle Guidelines

- **Maximum length**: 43 characters
- **Style**: Action-oriented, concise
- **Purpose**: Explain what users can do with the App Clip instantly

## Current Subtitles

| Language | Locale | Subtitle |
|----------|--------|----------|
| English | en-US | Track your lifts instantly |
| German | de-DE | Trainingsfortschritte sofort erfassen |
| Spanish | es-ES | Registra tus levantamientos al instante |
| French | fr-FR | Suivez vos séances instantanément |
| Italian | it | Registra i tuoi allenamenti all'istante |
| Japanese | ja | トレーニングを即座に記録 |
| Korean | ko | 운동을 즉시 기록하세요 |
| Portuguese | pt-PT | Regista os teus treinos instantaneamente |
| Romanian | ro | Înregistrează-ți antrenamentele instant |
| Swedish | sv | Registrera dina lyft direkt |

## Usage

These subtitles must be manually entered in App Store Connect for each locale:

1. Go to App Store Connect
2. Select your app
3. Navigate to App Clips section
4. For each locale, enter the subtitle from the corresponding `subtitle.txt` file

## Note

Unlike app metadata, fastlane does not currently support automated App Clip metadata uploads. These files serve as a reference for manual entry and ensure consistency across updates.
