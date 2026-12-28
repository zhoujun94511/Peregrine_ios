#import "PGObservationTrace.h"
#import "PGElementGeometry.h"
#import "PGHitTestEvidence.h"
#import "PGVisibilityEvidence.h"
#import "PGTreeIntegrity.h"
#import "PGSnapshotStructure.h"
#import "PGStepScreen.h"
#import "PGElementTree.h"
#import "PGOperate.h"
#import "PGOverlayGate.h"
#import <CoreFoundation/CoreFoundation.h>
#import <objc/runtime.h>
#import <CommonCrypto/CommonDigest.h>
#include <errno.h>
#include <fcntl.h>
#include <math.h>
#include <string.h>
#include <unistd.h>
#include <sys/stat.h>


static const NSUInteger PGTraceFileLimit = 32 * 1024 * 1024;
static const NSUInteger PGTraceRecordLimit = 2 * 1024 * 1024;
static const NSUInteger PGTraceCountLimit = 20000;
static const NSUInteger PGTraceSegmentLimit = 8;
static const NSUInteger PGTraceManifestLimit = 256 * 1024;
static NSString * const PGTraceManifestName = @"peregrine-observations.manifest.json";
static const NSUInteger PGTraceTailReserve = 4096 + 18 * 32768;
static const NSUInteger PGTraceStringLimit = 32768;
static const NSUInteger PGTraceNodeLimit = 5000;
static const NSUInteger PGTraceDepthLimit = 64;
static const NSUInteger PGTraceReuseMinimum = 1024;
static const NSUInteger PGTraceStructureReuseLimit = 256 * 1024;
static NSString * const PGTracePayloadCodec = @"previous_payload_v1";

NSString *PGTraceSegmentName(NSUInteger index);
NSString *PGTraceDigest(CC_SHA256_CTX context);
BOOL PGTraceStructureJoins(PGSnapshotStructure *structure,NSArray<PGElementNode *> *nodes);
BOOL PGTraceBodyTextPaths(id paths, NSArray<PGElementNode *> *nodes);
BOOL PGTraceBoolean(id value);
BOOL PGTraceNumber(id value);
BOOL PGTraceInteger(id value);
BOOL PGTraceString(id value);
BOOL PGTraceNullableString(id value);
NSDictionary *PGTraceRejected(NSString *reason);
BOOL PGTraceSpend(NSUInteger *remaining, NSUInteger count, NSString **reason);
id PGTraceCopyJSON(id value, NSUInteger depth, NSUInteger *remaining, NSString **reason);
NSDictionary *PGTraceFreeze(id value, NSString **reason);
NSString *PGTraceCodecRejection(id value);
BOOL PGTraceKeys(id value, NSArray<NSString *> *keys);
BOOL PGTraceTuple(id value, NSUInteger count, BOOL integers);
id PGTraceStringField(id value, NSUInteger *remaining, NSString **reason);
id PGTraceEncodeNodes(id nodes, NSUInteger depth, NSUInteger *count, NSUInteger *remaining, NSString **reason);
BOOL PGTraceDecodeNodes(id fields, NSUInteger depth, NSUInteger *count, NSArray<PGElementNode *> **result, NSString **reason);
void PGTraceError(NSError **error, NSString *reason);
NSData *PGTraceReadFile(NSString *path, NSUInteger limit, NSError **error);
id PGTraceReadJSON(NSData *data, NSError **error);
BOOL PGTraceValidManifest(id manifest);
NSData *PGTraceReusableBytes(id value, BOOL allInlineSources);
BOOL PGTraceStructureCost(id value, NSUInteger depth, NSUInteger *remaining);
NSData *PGTraceReusableStructureBytes(id parent);
