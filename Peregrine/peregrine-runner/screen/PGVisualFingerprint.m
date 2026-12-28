#import "PGVisualFingerprint.h"
#import <Vision/Vision.h>
#include <math.h>

static const NSUInteger PGVisualFingerprintCacheCapacity = 64;
static const NSUInteger PGVisualFingerprintSceneCapacity = 32;
// Tight cosine threshold (0.03) merges only genuinely static screens with minor
// clock/cursor jitter without collapsing active 3D game frames into one cluster.
static const float PGVisualFingerprintDefaultSameSceneThreshold = 0.03f;

@implementation PGVisualFingerprint
{
    NSMutableDictionary<NSNumber *, NSData *> *_cache;
    NSMutableOrderedSet<NSNumber *> *_cacheOrder;
    NSMutableDictionary<NSNumber *, NSNumber *> *_canonicalByRaw;
    NSMutableArray<NSDictionary *> *_scenePrototypes;
}

- (instancetype)init
{
    self = [super init];
    if(self != nil)
    {
        _enabled = YES;
        _sameSceneThreshold = PGVisualFingerprintDefaultSameSceneThreshold;
        _cache = [NSMutableDictionary dictionary];
        _cacheOrder = [NSMutableOrderedSet orderedSet];
        _canonicalByRaw = [NSMutableDictionary dictionary];
        _scenePrototypes = [NSMutableArray array];
    }
    return self;
}

+ (BOOL)enabledFromEnvironment:(NSDictionary<NSString *, NSString *> *)environment
{
    NSString *raw = environment[@"PEREGRINE_VISUAL_FINGERPRINT"] ?: environment[@"TEST_RUNNER_PEREGRINE_VISUAL_FINGERPRINT"];
    if(raw.length == 0) return YES;
    NSString *lower = [[raw stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] lowercaseString];
    if([@[@"0", @"false", @"no", @"off", @"disable", @"disabled"] containsObject:lower]) return NO;
    return YES;
}

+ (NSData *)featurePrintDataForImage:(CGImageRef)image
{
    if(image == NULL) return nil;
    if(@available(iOS 13.0, macOS 10.15, *))
    {
        @try {
            VNGenerateImageFeaturePrintRequest *request = [[VNGenerateImageFeaturePrintRequest alloc] init];
            VNImageRequestHandler *handler = [[VNImageRequestHandler alloc] initWithCGImage:image options:@{}];
            NSError *error = nil;
            if(![handler performRequests:@[request] error:&error] || error != nil) return nil;
            VNFeaturePrintObservation *obs = request.results.firstObject;
            if(obs == nil || obs.elementType != VNElementTypeFloat || obs.elementCount == 0) return nil;
            NSData *data = obs.data;
            if(data.length < obs.elementCount * sizeof(float)) return nil;
            return [data copy];
        } @catch (NSException *exception) {
            return nil;
        }
    }
    return nil;
}

+ (float)cosineDistanceBetween:(NSData *)first and:(NSData *)second
{
    if(first.length < sizeof(float) || first.length != second.length || (first.length % sizeof(float)) != 0)
    {
        return -1.0f;
    }
    NSUInteger count = first.length / sizeof(float);
    const float *a = (const float *)first.bytes;
    const float *b = (const float *)second.bytes;
    double dot = 0.0, normA = 0.0, normB = 0.0;
    for(NSUInteger i = 0; i < count; i++)
    {
        double av = a[i], bv = b[i];
        if(!isfinite(av) || !isfinite(bv)) return -1.0f;
        dot += av * bv;
        normA += av * av;
        normB += bv * bv;
    }
    if(normA <= 1e-12 || normB <= 1e-12) return -1.0f;
    double cosine = dot / (sqrt(normA) * sqrt(normB));
    if(cosine > 1.0) cosine = 1.0;
    if(cosine < -1.0) cosine = -1.0;
    return (float)(1.0 - cosine);
}

- (NSData *)featureVectorForImage:(CGImageRef)image
                      fingerprint:(uint64_t)fingerprint
                         cacheHit:(BOOL *)cacheHit
                   durationMillis:(double *)durationMillis
{
    if(cacheHit != NULL) *cacheHit = NO;
    if(durationMillis != NULL) *durationMillis = 0.0;
    if(!self.enabled) return nil;
    if(fingerprint != 0)
    {
        NSNumber *key = @(fingerprint);
        NSData *cached = _cache[key];
        if(cached != nil)
        {
            [_cacheOrder removeObject:key];
            [_cacheOrder addObject:key];
            if(cacheHit != NULL) *cacheHit = YES;
            return cached;
        }
    }
    if(image == NULL && self.featureExtractor == nil) return nil;
    NSTimeInterval started = NSProcessInfo.processInfo.systemUptime;
    NSData *vector = self.featureExtractor != nil
        ? self.featureExtractor(image)
        : [PGVisualFingerprint featurePrintDataForImage:image];
    double elapsed = (NSProcessInfo.processInfo.systemUptime - started) * 1000.0;
    if(durationMillis != NULL) *durationMillis = elapsed > 0.0 ? elapsed : 0.0;
    if(vector != nil && fingerprint != 0)
    {
        NSNumber *key = @(fingerprint);
        _cache[key] = vector;
        [_cacheOrder removeObject:key];
        [_cacheOrder addObject:key];
        while(_cacheOrder.count > PGVisualFingerprintCacheCapacity)
        {
            NSNumber *evict = _cacheOrder.firstObject;
            [_cacheOrder removeObjectAtIndex:0];
            if(evict != nil) [_cache removeObjectForKey:evict];
        }
    }
    return vector;
}

- (BOOL)isSameSceneBetween:(NSData *)first and:(NSData *)second distance:(float *)distance
{
    float d = [PGVisualFingerprint cosineDistanceBetween:first and:second];
    if(distance != NULL) *distance = d;
    if(d < 0.0f) return NO;
    return d <= self.sameSceneThreshold;
}

- (uint64_t)canonicalFingerprintForImage:(CGImageRef)image
                          rawFingerprint:(uint64_t)rawFingerprint
                         matchedExisting:(BOOL *)matchedExisting
                                distance:(float *)distance
                          durationMillis:(double *)durationMillis
{
    if(matchedExisting != NULL) *matchedExisting = NO;
    if(distance != NULL) *distance = -1.0f;
    if(durationMillis != NULL) *durationMillis = 0.0;
    if(!self.enabled || rawFingerprint == 0) return rawFingerprint;

    NSNumber *rawKey = @(rawFingerprint);
    NSNumber *mapped = _canonicalByRaw[rawKey];
    if(mapped != nil)
    {
        uint64_t canonical = mapped.unsignedLongLongValue;
        if(matchedExisting != NULL) *matchedExisting = (canonical != rawFingerprint);
        if(distance != NULL) *distance = 0.0f;
        return canonical;
    }

    BOOL cacheHit = NO;
    NSData *vec = [self featureVectorForImage:image fingerprint:rawFingerprint cacheHit:&cacheHit durationMillis:durationMillis];
    if(vec == nil) return rawFingerprint;

    float bestDist = -1.0f;
    NSInteger bestIdx = -1;
    for(NSUInteger i = 0; i < _scenePrototypes.count; i++)
    {
        NSData *protoVec = _scenePrototypes[i][@"vector"];
        float d = [PGVisualFingerprint cosineDistanceBetween:vec and:protoVec];
        if(d >= 0.0f && d <= self.sameSceneThreshold && (bestIdx < 0 || d < bestDist))
        {
            bestDist = d;
            bestIdx = (NSInteger)i;
        }
    }
    if(bestIdx >= 0)
    {
        NSDictionary *proto = _scenePrototypes[(NSUInteger)bestIdx];
        // Refresh LRU order of matched scene prototype.
        [_scenePrototypes removeObjectAtIndex:(NSUInteger)bestIdx];
        [_scenePrototypes addObject:proto];
        NSNumber *canonicalNum = proto[@"fingerprint"];
        if(_canonicalByRaw.count >= PGVisualFingerprintCacheCapacity * 2)
        {
            [_canonicalByRaw removeAllObjects];
        }
        _canonicalByRaw[rawKey] = canonicalNum;
        if(matchedExisting != NULL) *matchedExisting = YES;
        if(distance != NULL) *distance = bestDist;
        return canonicalNum.unsignedLongLongValue;
    }

    [_scenePrototypes addObject:@{@"fingerprint": rawKey, @"vector": vec}];
    while(_scenePrototypes.count > PGVisualFingerprintSceneCapacity)
    {
        [_scenePrototypes removeObjectAtIndex:0];
    }
    if(_canonicalByRaw.count >= PGVisualFingerprintCacheCapacity * 2)
    {
        [_canonicalByRaw removeAllObjects];
    }
    _canonicalByRaw[rawKey] = rawKey;
    return rawFingerprint;
}

- (void)resetCache
{
    [_cache removeAllObjects];
    [_cacheOrder removeAllObjects];
    [_canonicalByRaw removeAllObjects];
    [_scenePrototypes removeAllObjects];
}

@end
