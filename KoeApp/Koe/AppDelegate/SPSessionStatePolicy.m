#import "SPSessionStatePolicy.h"

BOOL SPSessionStateAllowsConfigReload(NSString *state) {
    if (state.length == 0) return YES;
    return [state isEqualToString:@"idle"] ||
           [state isEqualToString:@"completed"] ||
           [state isEqualToString:@"failed"] ||
           [state isEqualToString:@"error"];
}

BOOL SPSessionStateIsTerminal(NSString *state) {
    if (state.length == 0) return NO;
    return SPSessionStateAllowsConfigReload(state) ||
           [state isEqualToString:@"cancelled"];
}

SPCancelPressAction SPCancelPressActionForState(NSString *sessionState, BOOL tokenMatches) {
    if (!tokenMatches) return SPCancelPressActionIgnore;
    // Disarming is idempotent and never fires a spurious stop cue, so an
    // unknown state errs toward disarm instead of abort.
    if (sessionState.length == 0) return SPCancelPressActionDisarm;
    if (SPSessionStateIsTerminal(sessionState)) return SPCancelPressActionDisarm;
    return SPCancelPressActionAbort;
}
