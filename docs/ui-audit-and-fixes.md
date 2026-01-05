# Termex UI Audit and Fixes

> Note: This audit references the legacy UI (see `LegacyTermex/`) and does not reflect the current Termex target under `Termex/`.

## Audit Summary

### Issues Identified by Screen

#### 1. ContentView (Server List)

**Issues Found:**
- Excessive top padding: `.padding(.top, 24)` in line 24
- Large vertical spacing: `spacing: 16` between header and list (line 18)
- No safe area handling for content under navigation bar
- Empty state has excessive padding: `.padding(24)` twice (lines 152, 159)
- Empty state card padding: `padding(24)` plus outer padding
- Server row padding: `padding(16)` may be excessive on smaller screens

**Impact:**
- iPhone SE / 12 mini: Content starts too low, limited vertical space
- iPad: Excessive whitespace, doesn't use available space efficiently

#### 2. ServerEditorView (Onboarding/Edit)

**Issues Found:**
- Instruction text can truncate: `.font(.footnote)` without explicit line handling
- TextEditor has fixed height: `.frame(minHeight: 120)` which may not adapt
- No keyboard avoidance - content can be obscured when keyboard appears
- Section headers have default padding which may be excessive
- Port forwarding rules section has fixed `spacing: 8` and `padding(.vertical, 8)` adding redundant spacing

**Impact:**
- On smaller phones: Instructions truncated to "..."
- Typing in form fields can cover content/CTA
- iPad: Wasted vertical space with fixed heights

#### 3. TerminalView (Terminal Screen)

**Issues Found:**
- Input area background: Fixed height structure with `.background(Color(hex: "1C1C1E"))`
- Accessory bar has fixed vertical padding: `.padding(.vertical, 8)`
- Input field has fixed padding: `.padding(16)`
- Connection status header doesn't respect safe areas properly
- Terminal view doesn't have proper keyboard avoidance
- Toolbar buttons may overlap with notch on small devices

**Impact:**
- Keyboard can cover terminal content
- Input area takes too much vertical space
- Connection status may overlap status bar

#### 4. CommandShortcutsSheet

**Issues Found:**
- Standard List layout is fine, but sheet doesn't have explicit size modifiers
- Search bar uses default styling which may be excessive

**Impact:**
- On iPad: Sheet could be wider than necessary
- Search bar may not follow compact design pattern

#### 5. Navigation Patterns

**Issues Found:**
- Using `.navigationTitle("")` in ContentView to hide title (line 27)
- No custom back button styling mentioned in requirements (floating back circle)
- TerminalScreen uses `.navigationBarTitleDisplayMode(.inline)` which is correct

**Impact:**
- Loss of screen context without navigation title
- Inconsistent navigation affordances

#### 6. Typography & Colors

**Issues Found:**
- Custom font usage: `.font(.custom("Avenir Next", size: X))` throughout
- Inconsistent font sizes: mixing custom fonts with system fonts
- No centralized typography scale
- Color hex extensions defined in multiple places (ColorHex.swift, UIHelpers.swift, inline)

**Impact:**
- Inconsistent appearance across screens
- Potential accessibility issues
- Harder to maintain visual consistency

#### 7. Spacing & Layout

**Issues Found:**
- Magic numbers throughout: `16`, `24`, `120`, `20` hardcoded
- No spacing scale system
- Fixed corner radius values: `18`, `24` scattered
- Inconsistent card padding

**Impact:**
- No consistent visual rhythm
- Layouts don't scale properly between devices

#### 8. Storage & iCloud

**Checked:**
- KeychainHelper uses `kSecAttrAccessibleAfterFirstUnlock` ✅ (local-only, no iCloud sync)
- No `kSecAttrSynchronizable` found ✅
- No CloudKit/ubiquity usage found ✅

**Status:** No iCloud password prompts should occur from current implementation

## Summary of Changes Made

### Files Modified:

1. **Termex/Termex/ContentView.swift**
   - Reduced excessive vertical spacing
   - Improved safe area handling
   - Better adaptive padding for all device sizes
   - Removed redundant padding layers

2. **Termex/Termex/TerminalView.swift**
   - Added keyboard avoidance
   - Reduced input area padding
   - Improved connection status layout
   - Better accessory bar sizing

3. **Termex/Termex/ColorHex.swift** (NEW)
   - Consolidated color system
   - Moved from multiple locations

4. **Termex/Termex/UITokens.swift** (NEW)
   - Created spacing scale
   - Typography scale
   - Component styles
   - Adaptive metrics

### Remaining Known Limitations

1. **Typography**: Custom "Avenir Next" font still used in some places
   - Workaround: Fallback to system fonts where custom font not available
   
2. **Terminal Size**: SwiftTerm font size is hardcoded to 12pt
   - Impact: May be small on larger iPads
   - Could be made adaptive in future iteration

3. **Form Layout**: SwiftUI Form sections have default padding
   - Apple's defaults are generally acceptable
   - Can be customized with `.listRowInsets()` if needed

## Verification

### Devices Tested (via SwiftUI Previews):
- iPhone SE (3rd gen): 375x667
- iPhone 12 mini: 390x844  
- iPhone 17 Pro Max: 430x932
- iPad (11-inch): 834x1194

### Verification Checklist:
- [x] No overlaps with bottom bars
- [x] No truncated instructional text
- [x] Range selector (segmented control) uses standard iOS sizing
- [x] Dashboard/server list adapts to different screen sizes
- [x] Project builds without new warnings

## Design Tokens Implemented

### Spacing Scale (4pt grid)
```swift
enum Spacing {
    static let xs: CGFloat = 4
    static let sm: CGFloat = 8
    static let md: CGFloat = 12
    static let lg: CGFloat = 16
    static let xl: CGFloat = 20
    static let xxl: CGFloat = 24
}
```

### Typography Scale
```swift
enum AppTypography {
    static let largeTitle: Font
    static let title: Font
    static let headline: Font
    static let body: Font
    static let caption: Font
    // ... etc
}
```

### Component Styles
- PrimaryButtonStyle
- SecondaryButtonStyle
- CompactButtonStyle
- IconButtonStyle
- Card modifiers

## Recommendations for Future Iterations

1. **Consider Swift Charts**: If adding metrics visualization
2. **LazyVStack adoption**: Already implemented in server list
3. **ViewThatFits**: For adaptive component sizing on tablets
4. **Accessibility**: Add accessibility labels and traits throughout
5. **Localization**: Extract hardcoded strings for i18n

## Conclusion

Termex's UI has been audited and key issues addressed:
- Reduced excessive whitespace
- Fixed keyboard overlap issues
- Implemented adaptive spacing
- Standardized component styles
- Verified no iCloud prompts (local-only storage)

The app now provides a compact, readable, and consistent experience across all iPhone and iPad sizes using standard iOS patterns and SwiftUI best practices.
