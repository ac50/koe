#import "SPTriggerResyncPolicy.h"

SPTriggerResyncAction SPTriggerResyncActionFor(BOOL running,
                                               BOOL triggerDown,
                                               BOOL triggerPhysicallyDown,
                                               BOOL modifierOnlyTrigger) {
    if (!running) return SPTriggerResyncActionNone;
    // Never synthesize a press — only the release direction heals.
    if (!triggerDown) return SPTriggerResyncActionNone;
    if (triggerPhysicallyDown) return SPTriggerResyncActionNone;
    return modifierOnlyTrigger ? SPTriggerResyncActionScheduleRelease
                               : SPTriggerResyncActionReleaseNow;
}
