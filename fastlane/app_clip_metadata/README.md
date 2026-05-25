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
| English | en-US | AI-Assisted Weightlifting Coach |
| German | de-DE | KI-gestützter Krafttraining-Coach |
| Spanish | es-ES | Entrenador de pesas asistido por IA |
| French | fr-FR | Coach de musculation assisté par IA |
| Italian | it | Coach di sollevamento pesi con IA |
| Japanese | ja | AI搭載のウェイトリフティングコーチ |
| Korean | ko | AI 기반 웨이트리프팅 코치 |
| Portuguese | pt-PT | Treinador de musculação com IA |
| Romanian | ro | Antrenor de haltere asistat de IA |
| Swedish | sv | AI-assisterad tyngdlyftningscoach |

## Usage

These subtitles must be manually entered in App Store Connect for each locale:

1. Go to App Store Connect
2. Select your app
3. Navigate to App Clips section
4. For each locale, enter the subtitle from the corresponding `subtitle.txt` file

## Note

Unlike app metadata, fastlane does not currently support automated App Clip metadata uploads. These files serve as a reference for manual entry and ensure consistency across updates.
