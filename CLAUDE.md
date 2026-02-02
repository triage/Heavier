# Heavier iOS App - Development Guidelines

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
