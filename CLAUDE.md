# Heavier iOS App - Development Guidelines

## Internationalization (always applies)

**Heavier is an internationalized app. Never assume the user speaks, types, or reads English, or uses imperial units.** This applies to the iOS app, the Siri intents, and the cloud functions (including LLM prompts).

### User input (voice, text, LLM parsing)

- Input can be in **any language**. Siri transcripts, exercise names, and spoken units may be Spanish, German, Japanese, Russian, etc.
- **Never match English words in code** (e.g. a dict of `"pounds"`, `"kilos"`, `"reps"`, `"sets"`). Let the LLM interpret the input and return **language-neutral values**: numbers, booleans, and fixed codes like `"lb"`/`"kg"`. Server code validates those codes only.
- LLM prompts must say the input can be in any language and give examples in several languages and scripts. Do not translate user content (e.g. exercise names) unless the feature requires it.
- Never infer something from the input language or the user's locale that the user didn't say (e.g. German input does not mean kilograms).
- Integration tests for parsing features should cover non-English input, not just English.

### Output (UI, Siri dialogs, notifications)

- All user-facing strings go through localization: `String(localized:)` / `LocalizedStringResource` in Swift, with entries in the string catalogs (`Heavier/Extensions/Combine/Localizable.xcstrings`). Never build user-facing sentences from hard-coded English fragments.
- Format numbers, dates, and weights with locale-aware formatters (`NumberFormatter`, `DateFormatter`, the `NumberFormatter.Heavier` / `DateFormatter.Heaver` helpers), not string interpolation of raw values.
- When a cloud function returns text shown to the user, pass the user's language (the app sends `preferredLanguage`) and have the response written in it.

### Units

- Weights are stored in **kilograms**. Show them in the user's unit setting (`Settings.Units`) unless the user explicitly chose another unit for that interaction (e.g. said "20 kilograms" to Siri).
- Never hard-code pounds as the default unit in logic, prompts, or examples.

## Architecture Patterns

### Data Access in Views

**Do not put Core Data queries or data access logic directly in SwiftUI View files.**

Views should remain clean and focused on presentation logic. All data access should be delegated to dedicated service classes.

#### Bad Example (don't do this):
```swift
struct MyView: View {
    @Environment(\.managedObjectContext) var context

    // DON'T: Data access logic directly in the view
    private func fetchData() -> [Lift]? {
        let request = Lift.fetchRequest()
        return try? context.fetch(request)
    }
}
```

#### Good Example (do this instead):
```swift
// Service class handles all data access
public class MyDataService {
    private let context: NSManagedObjectContext

    public init(context: NSManagedObjectContext) {
        self.context = context
    }

    public func fetchData() -> [Lift]? {
        let request = Lift.fetchRequest()
        return try? context.fetch(request)
    }
}

// View uses the service
struct MyView: View {
    @Environment(\.managedObjectContext) var context

    private var dataService: MyDataService {
        MyDataService(context: context)
    }
}
```

### Service Classes

Service classes should be placed in:
- `Heavier/Services/` for general-purpose services used across the app
- `Heavier/View/Screens/<Feature>/` for services specific to a feature (co-located with the view)

#### Service Class Guidelines:

1. **Dependency Injection**: Accept dependencies (like `NSManagedObjectContext`) through the initializer
2. **Testability**: Design services to be easily testable by allowing injection of:
   - `Calendar` for date-based logic
   - `dateProvider: () -> Date` closure for controlling "now"
   - Mock contexts for Core Data operations
3. **Single Responsibility**: Each service should have a focused purpose
4. **Documentation**: Add doc comments explaining the service's purpose

Example service with testable design:
```swift
public class TodayWorkoutStatusService {
    private let context: NSManagedObjectContext
    private let calendar: Calendar
    private let dateProvider: () -> Date

    public init(
        context: NSManagedObjectContext,
        calendar: Calendar = .current,
        dateProvider: @escaping () -> Date = { Date() }
    ) {
        self.context = context
        self.calendar = calendar
        self.dateProvider = dateProvider
    }
}
```

### Unit Testing

Tests should be placed in `OverloadTests/` directory.

#### Testing Core Data Services:

Use an in-memory Core Data stack for testing:
```swift
private func createContext() -> NSManagedObjectContext {
    let description = NSPersistentStoreDescription()
    description.url = URL(fileURLWithPath: "/dev/null")
    let container = NSPersistentContainer(name: "Overload")
    container.persistentStoreDescriptions = [description]
    container.loadPersistentStores { _, error in
        if let error = error as NSError? {
            fatalError("Unresolved error \(error), \(error.userInfo)")
        }
    }
    return container.newBackgroundContext()
}
```

Use Swift Testing framework (`@Test` and `#expect`):
```swift
@Test func myTest() async throws {
    let context = createContext()
    let service = MyService(context: context, dateProvider: { fixedDate })

    let result = service.doSomething()
    #expect(result == expectedValue)
}
```

## Project Structure

```
Heavier/
├── Services/                    # General-purpose services
│   ├── TodayWorkoutStatusService.swift
│   ├── NotificationManager.swift
│   └── BackgroundFetchManager.swift
├── View/
│   ├── RootView.swift          # Main app view (keep clean, no data access)
│   └── Screens/
│       └── <Feature>/
│           ├── <Feature>View.swift
│           └── <Feature>Service.swift  # Feature-specific service
└── Data Model/
    └── CoreData/
        └── Extensions/         # Core Data model extensions
```

## Code Style

- Keep View files focused on UI layout and presentation
- Move business logic and data access to service classes
- Write unit tests for services, especially those with complex logic
- Use dependency injection for testability

### Avoid Magic Numbers

**Do not use literal numbers directly in code.** Extract them into named constants with documentation explaining their purpose.

#### Bad Example (don't do this):
```swift
// What does 3 mean? What does 0.5 mean?
if openCount == 3 {
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
        showPrompt = true
    }
}
```

#### Good Example (do this instead):
```swift
private enum Constants {
    /// Number of times user must open the view before showing the prompt
    static let promptOpenCountThreshold = 3
    /// Delay before showing prompt (allows view to render first)
    static let promptDelaySeconds: TimeInterval = 0.5
}

// Now the intent is clear
if openCount == Constants.promptOpenCountThreshold {
    DispatchQueue.main.asyncAfter(deadline: .now() + Constants.promptDelaySeconds) {
        showPrompt = true
    }
}
```

Use a `Constants` enum (caseless) within the type that uses the values. Add doc comments explaining what each constant represents and why that value was chosen.

### Adding New Files

**Always add newly-created `.swift` files to the Xcode project.**

Creating a file on disk is not enough — it must be added to `Heavier.xcodeproj/project.pbxproj` to be compiled. Use the `xcodegen` tool or manually add the file reference to ensure it's included in the build target.

For test files, ensure they are added to the `OverloadTests` target, not the main `Heavier` target.

## Pull Requests

**Every PR is iOS only or backend only — never both.**

- **iOS:** the app, its tests, the Core Data model and `Heavier.xcodeproj` (`Heavier/`, `OverloadTests/`, …).
- **Backend:** the Firebase Cloud Functions and their tests (`API/`).
- When a feature spans both, open two PRs and say in each which one it depends on. The backend usually merges and deploys first, so it must keep working for app versions that don't send the new fields yet. The app must cope with a backend that doesn't have them yet.
- Changes that are neither (docs, `.github/`, `.claude/`, `CLAUDE.md`) go in their own PR. Don't fold them into an iOS or backend PR.

## Preview Builds

A preview build of a working branch comes from the **Preview Release** GitHub Actions workflow (`.github/workflows/preview-release.yml`).

- It creates a GitHub pre-release tagged `preview-<MARKETING_VERSION>-<branch slug>-<short sha>` on the branch's newest commit.
- That `preview-*` tag triggers the **Xcode Cloud** build.
- To run it: Actions → **Preview Release** → **Run workflow**, then pick the branch under "Use workflow from". The branch must be pushed and must contain the workflow file (merge `main` into it if it was cut before the workflow existed).
- It refuses to run on `main` and won't re-tag a commit that already has a preview tag.
- Never create `preview-*` tags or releases by hand. The workflow is the one place they're made, so the tag format stays consistent.
- Claude can't start workflows here: the Claude GitHub App has no Actions write permission, so triggering returns `403 Resource not accessible by integration`. A person has to run it until that permission is granted.
