// Exclusive coordinator phases; inclusive region clocks remain separate.
// Each worker process owns its own installation and merges copied counters.
namespace squid_phase_profile;
import std;
import support.native;
import support.json;
import support.option;
import support.error;
import work_counters;
type Error=squid_error::Error;
enum Phase {other,assets,load,lex,parse,check,lower,freeze,validation,backend}
let phase_names=["other","assets","load","lex","parse","check","lower","freeze","validation","backend"];
let phases=[Phase.other,Phase.assets,Phase.load,Phase.lex,Phase.parse,Phase.check,Phase.lower,Phase.freeze,Phase.validation,Phase.backend];
fn phaseIndex(phase:Phase)->i64 {for value,index in phases {if value==phase {return index;}}abort("invalid phase");}
fn difference(now:u64,before:u64)->u64 {if now<before {return 0;}return now-before;}
fn add(a:u64,b:u64)->u64 {return squid_work_counters::saturating_add(a,b);}
struct Key {slot:u32=0,generation:u64=0}
struct Profile {key:Key=Key{..}}
struct ProfileState {
    live:bool=false,generation:u64=0,started:u64=0,previous:u64=0,active:Phase=Phase.other,
    checking:squid_work_counters::Frontend=squid_work_counters::Frontend{..},
    nanos:u64[10]=[0;10],requested_bytes:u64[10]=[0;10],allocations:u64[10]=[0;10],rss_growth_kib:u64[10]=[0;10],
    // Pooled requests are charged to the phase active when they happen;
    // these are the runtime's totals at the last charge.
    peak_rss_kib:u64=0,rss_sampled:u64=0,allocation_coverage:bool=false,seen_bytes:u64=0,seen_allocations:u64=0,
}
reusable var profiles:ProfileState[>..]=[];
var installed:Key=Key{..};
fn validProfile(key:Key)->bool {return key.slot!=0 && key.slot-1<profiles.len && profiles[key.slot-1].live && profiles[key.slot-1].generation==key.generation;}
fn state(self_:Profile)->ProfileState& {assert(validProfile(self_.key));return profiles[self_.key.slot-1];}
fn initProfile()->Profile {let now=squid_native::clock_ns();let generation=squid_native::fresh_owner_id();let coverage=(squid_native::runtime_observation(0)&1)!=0;var seen_bytes:u64=0;var seen_allocations:u64=0;if coverage {seen_bytes=squid_native::runtime_observation(8);seen_allocations=squid_native::runtime_observation(4);}let at=profiles.alloc_index(ProfileState{live:true,generation:generation,started:now,previous:now,peak_rss_kib:squid_native::peak_rss_kib(),rss_sampled:now,allocation_coverage:coverage,seen_bytes:seen_bytes,seen_allocations:seen_allocations,..});assert(at<0xffffffff);return Profile{Key{(at+1) as u32,generation}};}
fn deinit(self_:Profile&) {if self_.key.slot==0 {return;}assert(validProfile(self_.key) && installed!=self_.key);profiles[self_.key.slot-1].live=false;profiles.free(self_.key.slot-1);self_=Profile{..};}
fn sampleRss(self_:ProfileState&,phase:i64) {let peak=squid_native::peak_rss_kib();self_.rss_growth_kib[phase]=add(self_.rss_growth_kib[phase],difference(peak,self_.peak_rss_kib));self_.peak_rss_kib=max(self_.peak_rss_kib,peak);self_.rss_sampled=self_.previous;}
fn account(self_:ProfileState&) {let now=squid_native::clock_ns();let phase=phaseIndex(self_.active);self_.nanos[phase]=add(self_.nanos[phase],difference(now,self_.previous));self_.previous=now;if self_.allocation_coverage {squid_native::runtime_observation(0);let bytes=squid_native::runtime_observation(8);let count=squid_native::runtime_observation(4);self_.requested_bytes[phase]=add(self_.requested_bytes[phase],difference(bytes,self_.seen_bytes));self_.allocations[phase]=add(self_.allocations[phase],difference(count,self_.seen_allocations));self_.seen_bytes=bytes;self_.seen_allocations=count;}if difference(now,self_.rss_sampled)>=2000000 {self_.sampleRss(phase);}}
// Requested bytes and allocations are those of pooled owners; null when the
// runtime does not observe its pools.
struct PhaseRecord {us:u64=0,requested_bytes:squid_support::Option<u64> =squid_support::none<u64>(),allocations:squid_support::Option<u64> =squid_support::none<u64>(),rss_growth_kib:u64=0}
fn jsonStringify(self_:PhaseRecord,writer:squid_json::Writer&)->Error {return squid_json::jsonStringify(self_,writer);}
struct Record {profiled:bool=false,total_us:u64=0,peak_rss_kib:u64=0,phases:PhaseRecord[10]=[PhaseRecord{..};10],checking:squid_work_counters::Frontend=squid_work_counters::Frontend{..},allocation_coverage:bool=false}
fn jsonStringify(self_:Record,writer:squid_json::Writer&)->Error {
    let error=writer.beginObject();if error!=squid_error::Error.none {return error;}if self_.profiled {
        writer.field("total_us",self_.total_us);writer.field("peak_rss_kib",self_.peak_rss_kib);writer.key("phases");writer.beginObject();for name,index in phase_names {writer.field(name,self_.phases[index]);}writer.endObject();writer.field("checking",self_.checking);
    }writer.endObject();return writer.failure;
}
fn record(self_:Profile&)->Record {let data .= self_.state();data.account();data.sampleRss(phaseIndex(data.active));var result=Record{profiled:true,total_us:difference(data.previous,data.started)/1000,peak_rss_kib:data.peak_rss_kib,checking:data.checking,allocation_coverage:data.allocation_coverage,..};for ns,index in data.nanos {result.phases[index].us=ns/1000;result.phases[index].rss_growth_kib=data.rss_growth_kib[index];if data.allocation_coverage {result.phases[index].requested_bytes=squid_support::some(squid_native::atomic_load(data.requested_bytes[index]));result.phases[index].allocations=squid_support::some(squid_native::atomic_load(data.allocations[index]));}}return result;}
struct Installation {previous:Key=Key{..}}
fn install(profile:Profile&)->Installation {assert(validProfile(profile.key));let result=Installation{installed};installed=profile.key;return result;}
fn restore(self_:Installation) {assert(self_.previous.slot==0 || validProfile(self_.previous));installed=self_.previous;}
struct Scope {profile:Key=Key{..},previous:Phase=Phase.other}
fn enter(phase:Phase)->Scope {if installed.slot==0 {return Scope{..};}assert(validProfile(installed));let data:ProfileState& =profiles[installed.slot-1];data.account();let previous=data.active;data.active=phase;tracePhases(data);return Scope{installed,previous};}
fn exit(self_:Scope) {if self_.profile.slot==0 {return;}assert(validProfile(self_.profile));let data:ProfileState& =profiles[self_.profile.slot-1];data.account();data.active=self_.previous;tracePhases(data);}

enum Space {source,core}
fn spaceName(space:Space)->const u8[:] {if space==Space.core {return "core";}return "source";}
struct Trace {key:Key=Key{..}}
struct TraceState {live:bool=false,generation:u64=0,started:u64=0,build:u32=0,next:u64=1,canonical:Trace=Trace{..}}
reusable var traces:TraceState[>..]=[];
var installed_trace:Key=Key{..};
var trace_space:Space=Space.source;
fn validTrace(key:Key)->bool {return key.slot!=0 && key.slot-1<traces.len && traces[key.slot-1].live && traces[key.slot-1].generation==key.generation;}
fn state(self_:Trace)->TraceState& {assert(validTrace(self_.key));return traces[self_.key.slot-1];}
fn initTrace(build:u32)->Trace {let generation=squid_native::fresh_owner_id();let at=traces.alloc_index(TraceState{live:true,generation:generation,started:squid_native::clock_ns(),build:build,..});assert(at<0xffffffff);let result=Trace{Key{(at+1) as u32,generation}};traces[at].canonical=result;return result;}
fn deinit(self_:Trace&) {if self_.key.slot==0 {return;}assert(validTrace(self_.key) && installed_trace!=self_.key);traces[self_.key.slot-1].live=false;traces.free(self_.key.slot-1);self_=Trace{..};}
fn elapsed(self_:Trace)->u64 {return difference(squid_native::clock_ns(),self_.state().started)/1000;}
fn currentTrace()->Trace? {if installed_trace.slot==0 {return null;}assert(validTrace(installed_trace));return traces[installed_trace.slot-1].canonical;}
struct TraceInstallation {previous:Key=Key{..}}
fn installTrace(trace:Trace?)->TraceInstallation {let previous=installed_trace;installed_trace=Key{..};if trace {assert(validTrace(trace.key));installed_trace=trace.key;}return TraceInstallation{previous};}
fn restore(self_:TraceInstallation) {assert(self_.previous.slot==0 || validTrace(self_.previous));installed_trace=self_.previous;}
struct SpaceScope {previous:Space=Space.source}
fn enterSpace(space:Space)->SpaceScope {let previous=trace_space;trace_space=space;return SpaceScope{previous};}
fn restore(self_:SpaceScope) {trace_space=self_.previous;}
fn cpuNanos()->squid_support::Option<u64> {if !squid_native::thread_cpu_available() {return squid_support::none<u64>();}return squid_support::some(squid_native::thread_cpu_ns());}
struct Region {owner:Key=Key{..},space:Space=Space.source,id:u64=0,stage:const u8[:]="",unit:u32=0,start:u32=0,end:u32=0,started:u64=0,cpu:squid_support::Option<u64> =squid_support::none<u64>()}
fn writeBegin(owner:Trace,space:Space,kind:const u8[:],writer:squid_json::Writer&)->Error {writer.beginObject();writer.field("build",owner.state().build);writer.field("space",spaceName(space));writer.field("kind",kind);return writer.failure;}
fn writeEnd(writer:squid_json::Writer&) {writer.endObject();if writer.failure!=squid_error::Error.none {return;}writer.out.push('\n');if writer.out.len>4096 {return;}squid_native::debug_write(writer.out[..]);}
fn region(stage:const u8[:],unit:u32,start:u32,end:u32)->Region {
    let owner .= currentTrace();if !owner {return Region{..};}let data .= owner.state();let id=squid_native::atomic_add(data.next,1);let value=Region{owner:owner.key,space:trace_space,id:id,stage:stage,unit:unit,start:start,end:end,started:owner.elapsed(),cpu:cpuNanos(),..};
    var bytes:u8[>..]=[];bytes.append("SQUID_PROFILE ");var writer=squid_json::Writer{out:bytes,options:squid_json::Options{..},..};writeBegin(owner,trace_space,"begin",writer);writer.field("id",id);writer.field("thread",squid_native::thread_id());writer.field("stage",stage);writer.field("unit",unit);writer.field("start",start);writer.field("end",end);writer.field("at_us",value.started);writeEnd(writer);return value;
}
fn exit(self_:Region) {self_.exitWithItems(0,0);}
fn exitWithItems(self_:Region,input_items:i64,output_items:i64) {
    if self_.owner.slot==0 {return;}assert(validTrace(self_.owner));let owner=Trace{self_.owner};let now=owner.elapsed();let cpu=cpuNanos();var cpu_us=squid_support::none<u64>();if cpu.present && self_.cpu.present {cpu_us=squid_support::some(difference(cpu.value,self_.cpu.value)/1000);}
    var bytes:u8[>..]=[];bytes.append("SQUID_PROFILE ");var writer=squid_json::Writer{out:bytes,options:squid_json::Options{..},..};writeBegin(owner,self_.space,"end",writer);writer.field("id",self_.id);writer.field("thread",squid_native::thread_id());writer.field("stage",self_.stage);writer.field("unit",self_.unit);writer.field("start",self_.start);writer.field("end",self_.end);writer.field("at_us",now);writer.field("us",difference(now,self_.started));writer.field("input_items",input_items);writer.field("output_items",output_items);writer.field("cpu_us",cpu_us);writeEnd(writer);
}
fn traceModule(unit:u32,filename:const u8[:],bytes:i64) {let owner .= currentTrace();if !owner {return;}var output:u8[>..]=[];output.append("SQUID_PROFILE ");var writer=squid_json::Writer{out:output,options:squid_json::Options{..},..};writeBegin(owner,trace_space,"module",writer);writer.field("unit",unit);writer.field("filename",filename);writer.field("bytes",bytes);writeEnd(writer);}
fn tracePhases(profile:const ProfileState&) {let owner .= currentTrace();if !owner {return;}var micros:u64[10]=[0;10];for ns,index in profile.nanos {micros[index]=ns/1000;}var output:u8[>..]=[];output.append("SQUID_PROFILE ");var writer=squid_json::Writer{out:output,options:squid_json::Options{..},..};writeBegin(owner,trace_space,"phases",writer);writer.field("active",phase_names[phaseIndex(profile.active)]);writer.field("phase_us",micros[..]);writer.field("at_us",owner.elapsed());writeEnd(writer);}

struct CheckingState {live:bool=false,generation:u64=0,work:squid_work_counters::Frontend=squid_work_counters::Frontend{..}}
reusable var checking_states:CheckingState[>..]=[];
var checking_capture:Key=Key{..};
struct CheckingCapture {previous:Key=Key{..},key:Key=Key{..}}
fn captureChecking(output:squid_work_counters::Frontend&)->CheckingCapture {let generation=squid_native::fresh_owner_id();let at=checking_states.alloc_index(CheckingState{live:true,generation:generation,..});assert(at<0xffffffff);let key=Key{(at+1) as u32,generation};let result=CheckingCapture{checking_capture,key};checking_capture=key;return result;}
fn restore(self_:CheckingCapture,output:squid_work_counters::Frontend&) {assert(checking_capture==self_.key && self_.key.slot!=0);let data:CheckingState& =checking_states[self_.key.slot-1];assert(data.live && data.generation==self_.key.generation);output.merge(data.work);checking_capture=self_.previous;data.live=false;checking_states.free(self_.key.slot-1);}
fn recordChecking(work:squid_work_counters::Frontend) {if checking_capture.slot!=0 {let data:CheckingState& =checking_states[checking_capture.slot-1];assert(data.live && data.generation==checking_capture.generation);data.work.merge(work);return;}if installed.slot==0 {return;}assert(validProfile(installed));let data:ProfileState& =profiles[installed.slot-1];if data.active==Phase.check {data.checking.merge(work);}}
