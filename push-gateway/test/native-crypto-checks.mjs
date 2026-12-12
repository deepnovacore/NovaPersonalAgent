import {CompactEncrypt} from 'jose';
import {spawnSync} from 'node:child_process';
import {mkdirSync,readFileSync,realpathSync} from 'node:fs';
import {resolve,join} from 'node:path';
import {fileURLToPath} from 'node:url';
import {createHash} from 'node:crypto';
const args=process.argv.slice(2),index=args.indexOf('--output-root');
if(index<0||!args[index+1])throw Error('required --output-root /existing/selected/build/root');
const root=realpathSync(args[index+1]);
const worktree=realpathSync(fileURLToPath(new URL('../..',import.meta.url)));
const runIndex=args.indexOf('--run-id'),runId=args[runIndex+1];
if(runIndex<0||!runId||!/^[-_A-Za-z0-9]{1,100}$/.test(runId))throw Error('required --run-id chat-id');
const output=join(root,'nova-push-native-'+createHash('sha256').update(worktree).digest('hex').slice(0,16),runId);mkdirSync(output,{recursive:true});
const source=resolve(worktree,'clients/flutter/android/app/src');
const compile=spawnSync('java',['--module','jdk.compiler/com.sun.tools.javac.Main','-d',output,join(source,'main/java/com/nova/nova_mobile/NovaPushJwe.java'),join(source,'test/java/com/nova/nova_mobile/NovaPushJweChecks.java')],{stdio:'inherit'});
if(compile.error)throw compile.error;
if(compile.status!==0)process.exit(compile.status??1);
// 12-hub-spec §2.7.1: the shared notice vectors, plus a JWE from an independent JOSE library.
const fixture=JSON.parse(readFileSync(join(worktree,'tests/fixtures/push-notice/v1/vectors.json'),'utf8'));
const plain=JSON.stringify({kind:'result',title:'NearSide',body:'跨端 JWE contract'});
const jose=await new CompactEncrypt(Buffer.from(plain)).setProtectedHeader({alg:'dir',enc:'A256GCM'}).encrypt(Buffer.from(fixture.key,'base64url'));
const java=argv=>{const r=spawnSync('java',['-cp',output,'com.nova.nova_mobile.NovaPushJweChecks',...argv],{stdio:'inherit'});if(r.status!==0)process.exit(r.status??1);};
for(const v of [...fixture.vectors,{name:'jose',compact:jose,plaintext:plain}])java(['open',fixture.key,v.compact,Buffer.from(v.plaintext).toString('base64url'),v.name]);
// NovaPushJwe opens the JWE only; a notice-layer reject is checked where the notice is read.
for(const r of fixture.rejects)if(r.layer!=='notice')java(['reject',r.key??fixture.key,r.compact,r.name]);
console.log('PASS Android notice core: shared vectors, rejects, JOSE interop');
if(process.platform==='darwin'){
 const binary=join(output,'space-date-check');
 const compiled=spawnSync('swiftc',['-module-cache-path',join(output,'swift-cache'),join(worktree,'clients/flutter/ios/Runner/NovaSpaceDate.swift'),join(worktree,'clients/flutter/tool/space_date_test.swift'),'-o',binary],{stdio:'inherit'});
 if(compiled.error)throw compiled.error;if(compiled.status!==0)process.exit(compiled.status??1);
 const dates=spawnSync(binary,[],{stdio:'inherit'});if(dates.error)throw dates.error;if(dates.status!==0)process.exit(dates.status??1);
 const notices=join(output,'push-notice-check');
 const built=spawnSync('swiftc',['-module-cache-path',join(output,'swift-cache'),join(worktree,'clients/flutter/ios/Runner/NovaPushCrypto.swift'),join(worktree,'clients/flutter/tool/push_notice_test.swift'),'-o',notices],{stdio:'inherit'});
 if(built.error)throw built.error;if(built.status!==0)process.exit(built.status??1);
 const ran=spawnSync(notices,[join(worktree,'tests/fixtures/push-notice/v1/vectors.json')],{stdio:'inherit'});if(ran.error)throw ran.error;if(ran.status!==0)process.exit(ran.status??1);
}
