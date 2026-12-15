// Internal to KeroseenDiagnostics, not a product: Swift can't catch an
// Objective-C exception, so MetricKit's serializer and its past payloads are
// called from here, inside @try, with no Swift frame between a throw and its
// catch. On the iOS 26.3 Simulator, MetricKit's serializer raised one for
// made-up call stacks over about 130 frames deep.
//
// Built without -fobjc-arc-exceptions (SwiftPM takes no unsafe flags in a
// package used as a dependency), so a caught exception can leak the objects
// that call had made: acceptable on a path that should never run.
#import <Foundation/Foundation.h>
#import <MetricKit/MetricKit.h>

NS_ASSUME_NONNULL_BEGIN

/// `[payload dictionaryRepresentation]` (an `MXDiagnosticPayload`), or nil,
/// with the exception's name in `thrown`, if it raises.
NSDictionary *_Nullable KeroseenDictionaryRepresentation(id payload, NSString *_Nullable *_Nonnull thrown);

/// `MXMetricManager.sharedManager.pastDiagnosticPayloads`, oldest
/// `timeStampBegin` first, or nil, with the exception's name in `thrown`, if
/// it raises.
NSArray<MXDiagnosticPayload *> *_Nullable KeroseenPastDiagnosticPayloads(NSString *_Nullable *_Nonnull thrown);

NS_ASSUME_NONNULL_END
