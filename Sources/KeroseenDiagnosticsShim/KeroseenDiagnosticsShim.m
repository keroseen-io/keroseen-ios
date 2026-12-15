#import "KeroseenDiagnosticsShim.h"

static NSString *KeroseenName(id thrown) {
    return [thrown isKindOfClass:[NSException class]] ? [(NSException *)thrown name] : NSStringFromClass([thrown class]);
}

NSDictionary *KeroseenDictionaryRepresentation(id payload, NSString **thrown) {
    @try {
        return [(MXDiagnosticPayload *)payload dictionaryRepresentation];
    } @catch (id exception) {
        *thrown = KeroseenName(exception);
        return nil;
    }
}

NSArray<MXDiagnosticPayload *> *KeroseenPastDiagnosticPayloads(NSString **thrown) {
    @try {
        NSSortDescriptor *oldest = [NSSortDescriptor sortDescriptorWithKey:@"timeStampBegin" ascending:YES];
        return [MXMetricManager.sharedManager.pastDiagnosticPayloads sortedArrayUsingDescriptors:@[oldest]];
    } @catch (id exception) {
        *thrown = KeroseenName(exception);
        return nil;
    }
}
