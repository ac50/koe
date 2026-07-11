#import <Foundation/Foundation.h>

/// Classification of session-state strings shared by SPAppDelegate and the
/// logic tests. The vocabulary covers the Rust core's SessionState display
/// strings (not all of which are emitted over the state_changed callback —
/// "completed" settles internally after final-text delivery), the literal
/// "cancelled" emitted on abort, and the states SPAppDelegate assigns itself.

/// YES when the session has settled enough to apply a config reload.
/// "cancelled" is excluded: the Rust core follows it with "idle" almost
/// immediately, so reloads wait for the follow-up state.
BOOL SPSessionStateAllowsConfigReload(NSString *_Nullable state);

/// YES for every state that ends a session's lifecycle, including
/// "cancelled". A session can settle without delivering text or an error
/// (a silent recording emits only "idle"), and the cancel hotkey must
/// disarm on every terminal state — an armed handler that outlives its
/// session swallows the cancel key (default ESC) system-wide.
BOOL SPSessionStateIsTerminal(NSString *_Nullable state);

/// What a cancel-hotkey press should do, given the session it was armed for.
typedef NS_ENUM(NSInteger, SPCancelPressAction) {
    /// The press belongs to a superseded session — leave the current
    /// session's handler alone.
    SPCancelPressActionIgnore,
    /// The session already settled; the handler is stale. Disarm it so the
    /// cancel key stops being consumed, but do not run the abort side
    /// effects (stop cue, overlay dismissal).
    SPCancelPressActionDisarm,
    /// The session is in flight — run the full abort.
    SPCancelPressActionAbort,
};

/// Decide how to service a cancel-hotkey press. `tokenMatches` is whether
/// the token captured when the handler was armed still names the current
/// session. An empty/unknown state means the armed handler is stale by
/// definition, so it disarms rather than aborts.
SPCancelPressAction SPCancelPressActionForState(NSString *_Nullable sessionState, BOOL tokenMatches);
