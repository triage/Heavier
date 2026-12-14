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
| English | en-US | Data-Backed Weightlifting Coach |
| German | de-DE | Datenbasierter Krafttraining-Coach |
| Spanish | es-ES | Entrenador de pesas basado en datos |
| French | fr-FR | Coach de musculation basé sur les données |
| Italian | it | Coach di pesi basato sui dati |
| Japanese | ja | データに基づくウェイトリフティングコーチ |
| Korean | ko | 데이터 기반 웨이트리프팅 코치 |
| Portuguese | pt-PT | Treinador de musculação baseado em dados |
| Romanian | ro | Antrenor de haltere bazat pe date |
| Swedish | sv | Databaserad tyngdlyftningscoach |

## Usage

These subtitles must be manually entered in App Store Connect for each locale:

1. Go to App Store Connect
2. Select your app
3. Navigate to App Clips section
4. For each locale, enter the subtitle from the corresponding `subtitle.txt` file

## Note

Unlike app metadata, fastlane does not currently support automated App Clip metadata uploads. These files serve as a reference for manual entry and ensure consistency across updates.
