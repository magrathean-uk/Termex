# AGENTS.md

This file contains guidelines and commands for agents working on the Termex codebase.

## Build Commands

Termex is an Xcode project with Swift Package Manager dependencies.

### Building the Project
```bash
# Build the project
xcodebuild -project Termex/Termex.xcodeproj -scheme Termex -configuration Debug build

# Build for release
xcodebuild -project Termex/Termex.xcodeproj -scheme Termex -configuration Release build

# Clean build
xcodebuild -project Termex/Termex.xcodeproj -scheme Termex clean
```

### Running Tests
No test suite exists in this project yet. Tests should be added using XCTest.

### Dependencies
Swift Package Manager dependencies are defined in the Xcode project:
- swift-nio (>= 2.0.0)
- swift-nio-ssh (>= 0.9.0)
- swift-crypto (>= 2.0.0)
- SwiftTerm (>= 1.2.2)

## Code Style Guidelines

### Imports and Organization
- Group imports: Foundation, SwiftUI, then third-party libraries
- Use `@preconcurrency import` for libraries not yet Swift 6 ready (e.g., NIOSSH)
- Separate sections with MARK comments:
  ```swift
  // MARK: - Public API
  // MARK: - Private Helpers
  // MARK: - Delegates
  ```

### Naming Conventions
- **Types**: PascalCase (e.g., `HostConfig`, `SSHClient`)
- **Functions/Methods**: camelCase, verb-first (e.g., `startShell()`, `execute()`)
- **Variables**: camelCase, descriptive (e.g., `hostConfig`, `connectionState`)
- **Constants**: camelCase (e.g., `shared`, `serverLoop`)
- **Enums**: PascalCase with lowercase cases (e.g., `AuthMethod.password`)
- **Protocol Names**: Use `ing` suffix for protocols that are capabilities (e.g., `SSHExecuting`)
- **Private Types**: Prefix with `private` keyword, use descriptive names

### Types and Swift Features
- Use `actor` for types requiring thread-safe state (e.g., `SSHClient`)
- Use `final class` for reference types that shouldn't be subclassed
- Use `struct` for value types (e.g., `HostConfig`, `PortForwardRule`)
- Use `enum` for discriminated unions with associated values (e.g., `AuthMethod`, `ConnectionState`)
- Implement `Codable` for persistent models
- Implement `Identifiable` for SwiftUI collection types
- Implement `Equatable` for value types that compare for equality

### SwiftUI Conventions
- Views are `struct`s conforming to `View`
- Use `@State` for local view state
- Use `@Binding` for parent-child state flow
- Use `@Environment` for system-provided values
- Use `@MainActor` for view models and UI-bound classes
- Use `@Published` properties in `ObservableObject` view models
- Prefer `NavigationView`/`NavigationStack` over manual sheet presentation
- Use `EnvironmentValues` sparingly, prefer dependency injection
- Keep SwiftUI views focused on presentation, move business logic to view models

### Async/Await Patterns
- Use `async`/`await` for asynchronous operations instead of closures
- Use `Task { }` to bridge async code into sync contexts
- Use `@MainActor.run { }` to update UI from async contexts
- Use `withCheckedThrowingContinuation` to bridge callback-based APIs
- Store task references to manage cancellation: `private var outputTask: Task<Void, Never>?`

### Error Handling
- Define custom error types conforming to `Error` and `LocalizedError`
  ```swift
  enum SSHError: Error, LocalizedError {
      case connectionFailed(String)
      case timeout
      var errorDescription: String? { ... }
  }
  ```
- Use `throws` in function signatures for recoverable errors
- Use `try?` for operations where failure is acceptable
- Never use `try!` except in initializers for app startup (e.g., `ModelContainer`)
- Return `Result` types when you need to capture errors without throwing

### SwiftData and Persistence
- Models inherit from `@Model` macro
- Use `@Query` for fetching in SwiftUI views
- Use `modelContext.insert()` and `modelContext.save()` for persistence
- Use `modelContext.delete()` for removal
- Always call `try? modelContext.save()` after mutations

### Keychain Security
- Store sensitive data (passwords, keys, passphrases) in Keychain
- Use `KeychainHelper.save(id:data:)` and `KeychainHelper.read(id:)`
- Store UUID references in models, not actual data
- Use `kSecAttrAccessibleAfterFirstUnlock` for accessibility

### SSH and Networking Patterns
- Use `actor` for SSH client to ensure thread safety
- Use `NIO` event loops for async I/O
- Create sessions using `SSHClient.shared.startShell(on:)`
- Manage connections with connection pooling (see `resolveConnection`)
- Close sessions and clean up resources in `deinit` or view disappear

### SwiftUI UIKit Interop
- Use `UIViewRepresentable` for wrapping UIKit views (e.g., `SwiftTermContainer`)
- Implement `Coordinator` for delegate patterns
- Store coordinator state in the coordinator class, not the representable struct
- Use `makeCoordinator()` to create coordinator instance

### Color and Theming
- Use SwiftUI `Color` extension for hex colors (see `ColorHex.swift`)
- Define custom palettes as static properties
- Use semantic colors where possible (`.accentColor`, `.secondary`)

### Comment Style
- Add comments for public APIs documenting parameters and return types
- Add inline comments for non-obvious logic
- Avoid redundant comments for self-evident code
- Keep comments concise and to the point

### File Organization
- Keep files focused on a single responsibility
- Place view models at the root level if shared, or within feature directories
- Keep protocol definitions separate from implementations
- Group related types with MARK comments
- Private types can be defined in the same file as their primary consumer

### SwiftUI View Patterns
- Extract reusable UI components into separate structs
- Use computed properties for complex view builders
- Prefer `.animation()` modifiers over explicit `withAnimation` blocks
- Use `@FocusState` for keyboard management
- Use `toolbar` for navigation bar actions

### Swift 6 Concurrency
- Mark types as `Sendable` when appropriate
- Use `NIOLoopBoundBox` for channel storage across event loops
- Avoid data races by using actor isolation
- Use `@preconcurrency` for third-party non-Sendable types
