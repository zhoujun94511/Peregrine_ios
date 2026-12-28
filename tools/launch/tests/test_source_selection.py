"""Production Stub ownership/probe outcomes; scripted transport, no network."""
import json
import hashlib
import os
from pathlib import Path
import platform
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[3]


@unittest.skipUnless(platform.system() == "Darwin", "requires Apple Foundation")
class SourceSelectionTests(unittest.TestCase):
    def test_production_selection_diagnostics(self):
        production = Path(os.environ.get("PEREGRINE_NATIVE_PRODUCTION_ROOT", ROOT / "Peregrine"))
        watched = [production / "peregrine-runner/screen/PGStubWatch.m",
                   production / "peregrine-runner/screen/PGStubWatch.h",
                   production / "peregrine-behavior/screen/PGStubClient.h", Path(__file__).resolve()]
        inputs = {str(path): path.read_bytes() for path in watched}
        source = r'''
#import "PGStubWatch.h"
#import <stdio.h>
#import <CoreFoundation/CoreFoundation.h>
@protocol PGSelectionAPI
- (NSDictionary *)diagnostics;
@end
@interface PGStubClient ()
@property BOOL scriptedAlive;
@property NSDictionary *scriptedInfo;
@property NSUInteger probes;
@property NSUInteger infos;
@end
@implementation PGStubClient
- (void)probeOnPort:(NSInteger)p within:(NSTimeInterval)s completion:(void(^)(BOOL))done {self.probes++;done(self.scriptedAlive);}
- (void)fetchAppInfoOnPort:(NSInteger)p completion:(void(^)(NSDictionary *))done {self.infos++;done(self.scriptedInfo);}
@end
int main(void) { @autoreleasepool {
    NSMutableArray *rows=[NSMutableArray array];
    NSArray *cases=@[
        @{@"name":@"port_disabled",@"port":@0,@"alive":@YES,@"info":@{@"bundle_id":@"target"},@"reason":@"port_disabled",@"result":@NO,@"probes":@0,@"infos":@0},
        @{@"name":@"transport_unavailable",@"port":@8800,@"alive":@NO,@"info":@{@"bundle_id":@"target"},@"reason":@"probe_failed",@"result":@NO,@"probes":@1,@"infos":@0},
        @{@"name":@"missing_ownership",@"port":@8800,@"alive":@YES,@"info":@{},@"reason":@"ownership_unavailable",@"result":@NO,@"probes":@1,@"infos":@1},
        @{@"name":@"wrong_owner",@"port":@8800,@"alive":@YES,@"info":@{@"bundle_id":@"foreign"},@"reason":@"ownership_mismatch",@"result":@NO,@"probes":@1,@"infos":@1},
        @{@"name":@"legacy_verified",@"port":@8800,@"alive":@YES,@"info":@{@"bundle_id":@"target"},@"reason":@"verified",@"result":@YES,@"probes":@1,@"infos":@1},
        @{@"name":@"new_verified",@"port":@8800,@"alive":@YES,@"info":@{@"bundle_id":@"target",@"source_capabilities":@{@"hit_test_version":@1,@"diagnostics_version":@1}},@"reason":@"verified",@"result":@YES,@"probes":@1,@"infos":@1}];
    for(NSDictionary *c in cases) {
        PGStubClient *client=[PGStubClient new];client.scriptedAlive=[c[@"alive"] boolValue];client.scriptedInfo=c[@"info"];
        PGStubWatch *watch=[[PGStubWatch alloc] initWithClient:client port:[c[@"port"] integerValue] bundleID:@"target"];
        BOOL alive=[watch probeAtLaunch];NSDictionary *d=[watch respondsToSelector:@selector(diagnostics)]?[(id<PGSelectionAPI>)watch diagnostics]:nil;
        BOOL typed=d && CFGetTypeID((__bridge CFTypeRef)d[@"stub_alive"])==CFBooleanGetTypeID() && CFGetTypeID((__bridge CFTypeRef)d[@"port_enabled"])==CFBooleanGetTypeID();
        BOOL passed=typed&&alive==[c[@"result"] boolValue]&&[d[@"selection_reason"] isEqual:c[@"reason"]]&&[d[@"stub_alive"] isEqual:c[@"result"]]&&[d[@"port_enabled"] boolValue]==([c[@"port"] integerValue]>0)&&client.probes==[c[@"probes"] unsignedIntegerValue]&&client.infos==[c[@"infos"] unsignedIntegerValue];
        if([c[@"name"] isEqual:@"new_verified"]) passed=passed&&[d[@"capabilities"] isEqual:c[@"info"][@"source_capabilities"]];
        [rows addObject:@{@"name":c[@"name"],@"passed":@(passed),@"diagnostics":d?:@{}}];
        if(alive) {
            client.scriptedAlive=NO;
            for(int i=0;i<5;i++) [watch noteTree:@[]];
            d=[watch respondsToSelector:@selector(diagnostics)]?[(id<PGSelectionAPI>)watch diagnostics]:nil;
            [rows addObject:@{@"name":[c[@"name"] stringByAppendingString:@"_lost"],@"passed":@(!watch.alive&&[d[@"selection_reason"] isEqual:@"tree_probe_lost"]),@"diagnostics":d?:@{}}];
        }
    }
    puts([[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:rows options:0 error:nil] encoding:NSUTF8StringEncoding].UTF8String);
    for(NSDictionary *r in rows) if(![r[@"passed"] boolValue]) return 1;
} return 0; }
'''
        with tempfile.TemporaryDirectory(prefix="peregrine-source-selection-") as folder:
            folder = Path(folder)
            path = folder / "main.m"
            path.write_text(source)
            archive = os.environ.get("PEREGRINE_WHITEBOX_REPORT_DIR")
            output = Path(archive) if archive else None
            if output:
                output.mkdir(parents=True, exist_ok=True)
                for index, (name, data) in enumerate(inputs.items()):
                    (output / ("selection-input-%d-" % index + Path(name).name)).write_bytes(data)
                (output / "selection-input-hashes.json").write_text(json.dumps({
                    name: hashlib.sha256(data).hexdigest() for name, data in inputs.items()}, indent=2))
                (output / "selection-input.m").write_text(source)
            command = ["xcrun", "--sdk", "macosx", "clang", "-fobjc-arc", "-fblocks", "-fmodules",
                       f"-fmodules-cache-path={folder / 'modules'}", "-framework", "Foundation",
                       "-I", str(production / "peregrine-runner/screen"),
                       "-I", str(production / "peregrine-behavior/screen"),
                       str(production / "peregrine-runner/screen/PGStubWatch.m"), str(path), "-o", str(folder / "selection")]
            compiled = subprocess.run(command, capture_output=True, text=True, timeout=90)
            if output:
                (output / "selection-compile.json").write_text(json.dumps({"argv": command, "exit_code": compiled.returncode,
                    "stdout": compiled.stdout, "stderr": compiled.stderr}, indent=2))
            self.assertEqual(compiled.returncode, 0, compiled.stderr)
            result = subprocess.run([str(folder / "selection")], capture_output=True, text=True, timeout=20)
            rows = json.loads(result.stdout)
            if output:
                (output / "selection-scenarios.json").write_text(json.dumps(rows, indent=2))
                (output / "selection-command.json").write_text(json.dumps(command))
                (output / "selection-input.m").write_text(source)
                (output / "selection.stderr").write_text(result.stderr)
                (output / "selection-input-check.json").write_text(json.dumps({
                    "unchanged": all(Path(name).read_bytes() == data for name, data in inputs.items()),
                    "execution_exit_code": result.returncode}, indent=2))
            self.assertTrue(all(Path(name).read_bytes() == data for name, data in inputs.items()), "selection inputs changed during compilation/execution")
            for row in rows:
                with self.subTest(row=row["name"]):
                    self.assertTrue(row["passed"], row)
            self.assertEqual(result.returncode, 0)
