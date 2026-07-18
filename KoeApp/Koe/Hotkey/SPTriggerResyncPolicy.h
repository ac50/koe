#import <Foundation/Foundation.h>

/// Decision table for re-synchronizing the hotkey monitor's `triggerDown`
/// with the trigger key's physical state after a gap in event coverage.
///
/// Trigger events can be lost while no observer is watching the keyboard:
/// the CGEventTap is torn down and rebuilt when its mode switches
/// (listen-only <-> active, e.g. arming the ESC cancel shortcut at session
/// start), or WindowServer disables the tap after a callback timeout. The
/// NSEvent monitors discard their copy of any event that arrives while a
/// live tap exists, so a release dropped in such a gap leaves `triggerDown`
/// stuck YES and the hold session recording until the user aborts.
///
/// The policy is deliberately asymmetric: only the release direction heals.
/// Synthesizing a press from a state poll could start a phantom recording,
/// which is far worse than asking the user to press the trigger again.
typedef NS_ENUM(NSInteger, SPTriggerResyncAction) {
    /// States agree (or healing would be unsafe) — do nothing.
    SPTriggerResyncActionNone,
    /// Modifier-only trigger stuck down: run the debounced release path,
    /// which re-verifies the physical state before ending the hold so a
    /// transiently mis-read flag cannot cut a live session short.
    SPTriggerResyncActionScheduleRelease,
    /// Key-code trigger stuck down: deliver the release immediately
    /// (regular keys do not flap the way modifier flags can).
    SPTriggerResyncActionReleaseNow,
};

SPTriggerResyncAction SPTriggerResyncActionFor(BOOL running,
                                               BOOL triggerDown,
                                               BOOL triggerPhysicallyDown,
                                               BOOL modifierOnlyTrigger);
