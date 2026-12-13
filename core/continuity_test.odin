package conversation

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"

CONTINUITY_FIXTURE :: `{"memories":[],"continuity":{"threads":[{"key":"trip","status":"active","text":"旅行候補は順に京都、金沢、松本。未決定。","source_ids":[1,2]}],"episodes":[{"key":"rain","text":"ユーザーが大会で友人と待機したと話した。","emotion":"ユーザーは緊張したと述べた。","scene":"雨の日の大会。日時と場所の詳細は不明。","scope":"real","source_ids":[1]}]}}`

ASSISTANT_STATE_FIXTURE :: `{"memories":[],"continuity":{"threads":[],"episodes":[],"assistant_state":{"emotion":"ほっとして嬉しい","reason":"ユーザーから試合が無事に終わったと聞いたため","event":"試合終了の報告を受けて一緒に喜んだ会話","scope":"shared","source_ids":[1,2]}}}`

@(test)
episodes_remain_searchable_after_scene_changes_restart_and_backup :: proc(t: ^testing.T) {
 dir,e:=os.make_directory_temp("","conversation-scenes-*",context.allocator)
 assert(e==nil)
 defer delete(dir)
 defer os.remove_all(dir)
 c:=strings.clone_to_cstring(dir)
 defer delete(c)
 defer conversation_close()
 assert(conversation_init(c))
 save_scene :: proc(key,text,scene,scope:string) {
  content:=strings.clone_to_cstring(text)
  defer delete(content)
  source:=conversation_add_message("user",content)
  assert(source>0)
  assert(conversation_add_message("assistant","その場面の話を続ける。")>0)
  payload,e:=json.marshal(struct {
   memories:[]json.Value,
   continuity:struct {threads:[]json.Value,episodes:[]struct {key,text,emotion,scene,scope:string,source_ids:[]i64}},
  }{{},{{},{{key,text,"ユーザーは安心したと話した。",scene,scope,[]i64{i64(source)}}}}})
  assert(e==nil)
  defer delete(payload)
  encoded:=strings.clone_to_cstring(string(payload))
  defer delete(encoded)
  assert(conversation_apply_job(scalar("SELECT max(id) FROM jobs"),encoded),string(conversation_error()))
 }
 save_scene("home-day1-trip","家で旅行相談を始めた。","初日、家、旅行相談","real")
 testing.expect_value(t,conversation_memory_count(),1)
 save_scene("home-day1-trip","家で旅行相談を始めた。","初日、家、旅行相談","real")
 testing.expect(t,conversation_memory_count()==1,"Unchanged scenes must not duplicate memories.")
 save_scene("home-day1-trip","家で旅行相談をして予算を決めた。","初日、家、旅行相談","real")
 testing.expect_value(t,conversation_memory_count(),2)
 testing.expect(t,scalar("SELECT count(*) FROM memory_current")==1,"The continuation must revise the same scene.")
 save_scene("cafe-day1","カフェでケーキを食べた。","初日、カフェ、お茶","real")
 save_scene("home-day2-trip","翌日も家で旅行相談をした。","翌日、家、旅行相談","real")
 save_scene("home-day2-clean","旅行相談を終えて家の掃除を始めた。","翌日、家、掃除","real")
 save_scene("home-day1-trip","劇の中で城への旅を相談した。","初日、城、旅の相談","fiction")
 testing.expect(t,scalar("SELECT count(*) FROM memory_current")==5,"Place, time, activity and scope must stay distinct.")
 for i in 0..<8 {
  key:=fmt.aprintf("later-%d",i)
  defer delete(key)
  save_scene(key,"別の場所で別の用事をした。","別の日、別の場所、別の用事","real")
 }
 for _ in 0..<35 {
  assert(conversation_add_message("user","無関係な雑談")>0)
  assert(conversation_add_message("assistant","話を続ける")>0)
  assert(conversation_apply_job(scalar("SELECT max(id) FROM jobs"),`{"memories":[],"continuity":{"threads":[],"episodes":[]}}`))
 }
 conversation_close()
 assert(conversation_init(c))
 output:=string(conversation_context("旅行相談"))
 testing.expect(t,strings.contains(output,"家で旅行相談をして予算を決めた。"),"An evicted scene must be searchable beyond recent messages.")
 testing.expect(t,strings.contains(output,"初日、家、旅行相談"))
 testing.expect(t,strings.contains(output,`"source_ids":[5]`),"Scene memories must retain their actual original evidence.")
 testing.expect(t,strings.contains(string(conversation_embedding_batch(0)),"初日、家、旅行相談"),"Scenes must also reach semantic indexing.")
 delta:=strings.clone_to_cstring(string(conversation_archive_delta(0)))
 defer delete(delta)
 conversation_close()
 target,e2:=os.make_directory_temp("","conversation-scenes-replay-*",context.allocator)
 assert(e2==nil)
 defer delete(target)
 defer os.remove_all(target)
 destination:=strings.clone_to_cstring(target)
 defer delete(destination)
 assert(conversation_init(destination))
 assert(conversation_apply_archive(delta),string(conversation_error()))
 assert(conversation_apply_archive(delta),string(conversation_error()))
 testing.expect_value(t,conversation_memory_count(),14)
 testing.expect_value(t,scalar("SELECT count(*) FROM memory_current"),13)
 testing.expect(t,strings.contains(string(conversation_context("旅行相談")),"家で旅行相談をして予算を決めた。"))
}

@(test)
episodes_accept_thirty_with_content_and_reject_thirty_one_atomically :: proc(t: ^testing.T) {
 dir,e:=os.make_directory_temp("","conversation-thirty-scenes-*",context.allocator)
 assert(e==nil)
 defer delete(dir)
 defer os.remove_all(dir)
 c:=strings.clone_to_cstring(dir)
 defer delete(c)
 defer conversation_close()
 assert(conversation_init(c))
 assert(conversation_add_message("user","三十の場面について話した")>0)
 assert(conversation_add_message("assistant","それぞれ別の場面として覚える")>0)
 text,_:=strings.repeat("a",1536)
 detail,_:=strings.repeat("b",256)
 fact,_:=strings.repeat("c",4096)
 defer delete(text)
 defer delete(detail)
 defer delete(fact)
 Episode :: struct {key,text,emotion,scene,scope:string,source_ids:[]i64}
 episodes:[dynamic]Episode
 defer delete(episodes)
 keys:[30]string
 defer { for key in keys do delete(key) }
 for i in 0..<30 {
  keys[i]=fmt.aprintf("scene-%d",i)
  append(&episodes,Episode{keys[i],text,detail,detail,"shared",[]i64{1}})
 }
 for count in 30..=31 {
  bytes,e:=json.marshal(struct {
   memories:[]struct {kind,actor,subject,key,text,scope,certainty:string,source_ids:[]i64},
   continuity:struct {threads:[]json.Value,episodes:[]Episode},
  }{{{"fact","user","user","detail",fact,"real","explicit",[]i64{1}}},{{},episodes[:]}})
  assert(e==nil)
  defer delete(bytes)
  testing.expect(t,len(bytes)>65536,"Thirty detailed scenes and extracted facts must pass the transport boundary together.")
  payload:=strings.clone_to_cstring(string(bytes))
  defer delete(payload)
  if count==30 {
   assert(conversation_apply_job(1,payload),string(conversation_error()))
   testing.expect_value(t,conversation_memory_count(),31)
   assert(conversation_add_message("user","さらに場面を追加")>0)
   assert(conversation_add_message("assistant","確認する")>0)
   append(&episodes,Episode{"scene-31","別の場面","","","shared",[]i64{3}})
  } else {
   testing.expect(t,!conversation_apply_job(2,payload))
   testing.expect(t,strings.contains(string(conversation_error()),"thirty episodes"))
   testing.expect_value(t,scalar("SELECT count(*) FROM continuity_revisions"),1)
   testing.expect_value(t,conversation_memory_count(),31)
   testing.expect(t,strings.contains(string(conversation_pending_job()),`"id":2`))
  }
 }
 delta:=strings.clone_to_cstring(string(conversation_archive_delta(0)))
 defer delete(delta)
 conversation_close()
 target,e2:=os.make_directory_temp("","conversation-thirty-scenes-replay-*",context.allocator)
 assert(e2==nil)
 defer delete(target)
 defer os.remove_all(target)
 destination:=strings.clone_to_cstring(target)
 defer delete(destination)
 assert(conversation_init(destination))
 assert(conversation_apply_archive(delta),string(conversation_error()))
 testing.expect_value(t,conversation_memory_count(),31)
 root,ok:=parse_json(transmute([]byte)string(conversation_context("場面")))
 assert(ok)
 defer json.destroy_value(root)
 state:=root.(json.Object)["continuity"].(json.Object)
 testing.expect_value(t,len(state["episodes"].(json.Array)),30)
}

@(test)
assistant_state_preserves_feeling_cause_and_originals_across_restart_and_archive :: proc(t: ^testing.T) {
 dir,e:=os.make_directory_temp("","conversation-feeling-*",context.allocator)
 assert(e==nil)
 defer delete(dir)
 defer os.remove_all(dir)
 c:=strings.clone_to_cstring(dir)
 defer delete(c)
 defer conversation_close()
 assert(conversation_init(c))
 assert(conversation_add_message("user","試合は無事に終わったよ。")>0)
 assert(conversation_add_message("assistant","ほっとした。一緒に喜べて嬉しい。")>0)
 assert(conversation_apply_job(1,ASSISTANT_STATE_FIXTURE),string(conversation_error()))
 testing.expect_value(t,string(conversation_assistant_emotion()),"ほっとして嬉しい")
 for _ in 0..<35 {
  assert(conversation_add_message("user","別の話")>0)
  assert(conversation_add_message("assistant","雑談を続ける")>0)
  assert(conversation_apply_job(scalar("SELECT max(id) FROM jobs"),`{"memories":[],"continuity":{"threads":[],"episodes":[]}}`))
 }
 conversation_close()
 assert(conversation_init(c))
 output:=string(conversation_context("無関係"))
 testing.expect(t,strings.contains(output,"ほっとして嬉しい"))
 testing.expect(t,strings.contains(output,"ユーザーから試合が無事に終わったと聞いたため"))
 testing.expect(t,strings.contains(output,"試合は無事に終わったよ。"),"Current feelings must retain their old original evidence even without a topic or episode.")
 delta:=strings.clone_to_cstring(string(conversation_archive_delta(0)))
 defer delete(delta)
 assert(conversation_export(c))
 conversation_close()
 destination,e2:=os.make_directory_temp("","conversation-feeling-replay-*",context.allocator)
 assert(e2==nil)
 defer delete(destination)
 defer os.remove_all(destination)
 target:=strings.clone_to_cstring(destination)
 defer delete(target)
 assert(conversation_init(target))
 poisoned,replaced:=strings.replace_all(string(delta),`\"source_ids\":[1,2]`,`\"source_ids\":[999,2]`)
 assert(replaced)
 defer delete(poisoned)
 poisoned_c:=strings.clone_to_cstring(poisoned)
 defer delete(poisoned_c)
 testing.expect(t,!conversation_apply_archive(poisoned_c))
 testing.expect_value(t,conversation_message_count(),0)
 assert(conversation_apply_archive(delta),string(conversation_error()))
 testing.expect(t,strings.contains(string(conversation_context("無関係")),"ほっとして嬉しい"))
 assert(conversation_add_message("user","気持ちが落ち着いたね")>0)
 assert(conversation_add_message("assistant","うん、落ち着いたよ")>0)
 assert(conversation_apply_job(scalar("SELECT max(id) FROM jobs"),`{"memories":[],"continuity":{"threads":[],"episodes":[],"assistant_state":null}}`))
 testing.expect(t,!strings.contains(string(conversation_context("無関係")),"ほっとして嬉しい"))
 testing.expect_value(t,string(conversation_assistant_emotion()),"")
}

@(test)
assistant_state_rejects_invalid_sources_and_fields_without_committing :: proc(t: ^testing.T) {
 dir,e:=os.make_directory_temp("","conversation-feeling-invalid-*",context.allocator)
 assert(e==nil)
 defer delete(dir)
 defer os.remove_all(dir)
 c:=strings.clone_to_cstring(dir)
 defer delete(c)
 defer conversation_close()
 assert(conversation_init(c))
 assert(conversation_add_message("user","試合終了")>0)
 assert(conversation_add_message("assistant","嬉しい")>0)
 for invalid in ([5]string{`"source_ids":[]`,`"source_ids":[999]`,`"source_ids":[1,1]`,`"source_ids":[0]`,`"source_ids":[1.5]`}) {
  bad,replaced:=strings.replace_all(string(ASSISTANT_STATE_FIXTURE),`"source_ids":[1,2]`,invalid)
  assert(replaced)
  payload:=strings.clone_to_cstring(bad)
  testing.expect(t,!conversation_apply_job(1,payload))
  delete(payload)
  delete(bad)
 }
 for invalid in ([3]string{`"emotion":""`,`"emotion":123`,`"emotion":"嬉しい","extra":true`}) {
  bad,replaced:=strings.replace_all(string(ASSISTANT_STATE_FIXTURE),`"emotion":"ほっとして嬉しい"`,invalid)
  assert(replaced)
  payload:=strings.clone_to_cstring(bad)
  testing.expect(t,!conversation_apply_job(1,payload))
  delete(payload)
  delete(bad)
 }
 testing.expect_value(t,scalar("SELECT count(*) FROM continuity_revisions"),0)
 testing.expect(t,strings.contains(string(conversation_pending_job()),`"id":1`))
 assert(conversation_apply_job(1,ASSISTANT_STATE_FIXTURE),string(conversation_error()))
}

@(test)
assistant_state_carry_forward_obeys_combined_byte_budget :: proc(t: ^testing.T) {
 dir,e:=os.make_directory_temp("","conversation-feeling-budget-*",context.allocator)
 assert(e==nil)
 defer delete(dir)
 defer os.remove_all(dir)
 c:=strings.clone_to_cstring(dir)
 defer delete(c)
 defer conversation_close()
 assert(conversation_init(c))
 assert(conversation_add_message("user","話をする")>0)
 assert(conversation_add_message("assistant","嬉しい")>0)
 feeling,e2:=strings.repeat("a",768)
 assert(e2==nil)
 defer delete(feeling)
 initial:=fmt.aprintf(`{{"memories":[],"continuity":{{"threads":[],"episodes":[],"assistant_state":{{"emotion":"%s","reason":"%s","event":"%s","scope":"shared","source_ids":[1,2]}}}}}}`,feeling,feeling,feeling)
 defer delete(initial)
 initial_c:=strings.clone_to_cstring(initial)
 defer delete(initial_c)
 assert(conversation_apply_job(1,initial_c),string(conversation_error()))
 assert(conversation_add_message("user","次の話")>0)
 assert(conversation_add_message("assistant","続ける")>0)
 topic,e3:=strings.repeat("b",1536)
 assert(e3==nil)
 defer delete(topic)
 threads:[6]struct {key,status,text:string,source_ids:[]i64}
 for key,i in ([6]string{"a","b","c","d","e","f"}) { threads[i]={key,"active",topic,[]i64{3}} }
 scene,_:=strings.repeat("s",180)
 defer delete(scene)
 episodes:[30]struct {key,text,emotion,scene,scope:string,source_ids:[]i64}
 keys:[30]string
 defer { for key in keys do delete(key) }
 for &episode,i in episodes {
  keys[i]=fmt.aprintf("scene-%d",i)
  episode={keys[i],topic,"",scene,"shared",[]i64{3}}
 }
 bytes,e4:=json.marshal(struct {
  memories:[0]i64,
  continuity:struct {threads: type_of(threads),episodes:type_of(episodes)},
 }{{},{threads,episodes}})
 assert(e4==nil)
 defer delete(bytes)
 testing.expect(t,len(bytes)<CONTINUITY_MAX_BYTES,"The new state fits alone but must fail after retaining the current feeling.")
 next:=strings.clone_to_cstring(string(bytes))
 defer delete(next)
 testing.expect(t,!conversation_apply_job(2,next))
 testing.expect(t,strings.contains(string(conversation_error()),"64 KiB"))
 testing.expect_value(t,scalar("SELECT count(*) FROM continuity_revisions"),1)
 testing.expect(t,strings.contains(string(conversation_pending_job()),`"id":2`))
}

@(test)
continuity_keeps_context_and_originals_after_unrelated_turns :: proc(t: ^testing.T) {
 dir,e:=os.make_directory_temp("","conversation-continuity-*",context.allocator)
 assert(e==nil)
 defer delete(dir)
 defer os.remove_all(dir)
 c:=strings.clone_to_cstring(dir)
 defer delete(c)
 defer conversation_close()
 assert(conversation_init(c))
 assert(conversation_add_message("user","雨の大会で友人と待った。緊張した。旅行候補は京都、金沢、松本。")>0)
 assert(conversation_add_message("assistant","旅行はこの順で三つの候補があるね。まだ決めていないね。")>0)
 assert(conversation_apply_job(1,CONTINUITY_FIXTURE),string(conversation_error()))
 for _ in 0..<35 {
  assert(conversation_add_message("user","別の話題で雑談する。")>0)
  assert(conversation_add_message("assistant","別の話を続ける。")>0)
  assert(conversation_apply_job(scalar("SELECT max(id) FROM jobs"),`{"memories":[]}`))
 }
 assert(conversation_add_message("user","二つ目にしよう。あのときは緊張したね。")>0)
 output:=string(conversation_context("二つ目"))
 testing.expect(t,strings.contains(output,`"continuity":`))
 testing.expect(t,strings.contains(output,`"through_id":2`))
 testing.expect(t,strings.contains(output,"ユーザーは緊張したと述べた。"))
 testing.expect(t,strings.contains(output,"雨の大会で友人と待った。緊張した。旅行候補は京都、金沢、松本。"),"An implicit reference must retain the original evidence beyond the recent window.")
 conversation_close()
 assert(conversation_init(c))
 testing.expect(t,strings.contains(string(conversation_context("unrelated")),"京都、金沢、松本"))
}

@(test)
continuity_invalid_evidence_rolls_back_memory_and_job :: proc(t: ^testing.T) {
 dir,e:=os.make_directory_temp("","conversation-continuity-invalid-*",context.allocator)
 assert(e==nil)
 defer delete(dir)
 defer os.remove_all(dir)
 c:=strings.clone_to_cstring(dir)
 defer delete(c)
 defer conversation_close()
 assert(conversation_init(c))
 assert(conversation_add_message("user","出来事を話す")>0)
 assert(conversation_add_message("assistant","返事")>0)
 bad :: `{"memories":[{"kind":"event","actor":"user","subject":"user","key":"event","text":"出来事","scope":"real","certainty":"explicit","source_ids":[1]}],"continuity":{"threads":[{"key":"bad","status":"active","text":"future","source_ids":[3]}],"episodes":[]}}`
 testing.expect(t,!conversation_apply_job(1,bad))
 testing.expect_value(t,conversation_memory_count(),0)
 testing.expect(t,strings.contains(string(conversation_pending_job()),`"id":1`))
 assert(conversation_apply_job(1,CONTINUITY_FIXTURE),string(conversation_error()))
 testing.expect(t,conversation_apply_job(1,CONTINUITY_FIXTURE))
 testing.expect_value(t,scalar("SELECT count(*) FROM continuity_revisions"),1)
}

@(test)
continuity_archive_replay_and_snapshot_preserve_state :: proc(t: ^testing.T) {
 dir,e:=os.make_directory_temp("","conversation-continuity-archive-*",context.allocator)
 assert(e==nil)
 defer delete(dir)
 defer os.remove_all(dir)
 c:=strings.clone_to_cstring(dir)
 defer delete(c)
 defer conversation_close()
 assert(conversation_init(c))
 assert(conversation_add_message("user","旅行と大会の話")>0)
 assert(conversation_add_message("assistant","候補の話")>0)
 assert(conversation_apply_job(1,CONTINUITY_FIXTURE),string(conversation_error()))
 delta:=strings.clone_to_cstring(string(conversation_archive_delta(0)))
 defer delete(delta)
 assert(conversation_export(c))
 path:=fmt.aprintf("%s/metadata.json",dir)
 defer delete(path)
 bytes,read_e:=os.read_entire_file(path,context.allocator)
 defer delete(bytes)
 assert(read_e==nil)
 root,ok:=parse_json(bytes)
 assert(ok)
 obj:=root.(json.Object)
 testing.expect_value(t,i64(obj["continuity_revisions"].(json.Integer)),1)
 snapshot:=fmt.aprintf("%s/%s/continuity_revisions-000000.jsonl",dir,string(obj["snapshot"].(json.String)))
 defer delete(snapshot)
 saved,saved_e:=os.read_entire_file(snapshot,context.allocator)
 defer delete(saved)
 assert(saved_e==nil && strings.contains(string(saved),"ユーザーは緊張"))
 json.destroy_value(root)
 conversation_close()
 target,e2:=os.make_directory_temp("","conversation-continuity-replay-*",context.allocator)
 assert(e2==nil)
 defer delete(target)
 defer os.remove_all(target)
 destination:=strings.clone_to_cstring(target)
 defer delete(destination)
 assert(conversation_init(destination))
 poisoned_root,poisoned_ok:=parse_json(transmute([]byte)string(delta),12)
 assert(poisoned_ok)
 for record in poisoned_root.(json.Object)["records"].(json.Array) {
  for event in record.(json.Object)["events"].(json.Array) {
   event_obj:=event.(json.Object)
   if string(event_obj["table"].(json.String))=="continuity_revisions" {
    row:=event_obj["row"].(json.Object)
    json.destroy_value(row["state"])
    row["state"]=json.String(strings.clone(`{"threads":[{"key":"bad","status":"active","text":"invented","source_ids":[999]}],"episodes":[]}`))
   }
  }
 }
 poisoned_bytes,poisoned_e:=json.marshal(poisoned_root)
 assert(poisoned_e==nil)
 poisoned:=strings.clone_to_cstring(string(poisoned_bytes))
 delete(poisoned_bytes)
 json.destroy_value(poisoned_root)
 defer delete(poisoned)
 testing.expect(t,!conversation_apply_archive(poisoned))
 testing.expect_value(t,conversation_message_count(),0)
 testing.expect_value(t,scalar("SELECT count(*) FROM continuity_revisions"),0)
 assert(conversation_apply_archive(delta),string(conversation_error()))
 assert(conversation_apply_archive(delta),string(conversation_error()))
 testing.expect(t,strings.contains(string(conversation_context("unrelated")),"雨の日の大会"))
 testing.expect_value(t,scalar("SELECT count(*) FROM continuity_revisions"),1)
}

@(test)
continuity_v3_upgrade_and_failed_update_preserve_previous_state :: proc(t: ^testing.T) {
 dir,e:=os.make_directory_temp("","conversation-continuity-upgrade-*",context.allocator)
 assert(e==nil)
 defer delete(dir)
 defer os.remove_all(dir)
 c:=strings.clone_to_cstring(dir)
 defer delete(c)
 defer conversation_close()
 assert(conversation_init(c))
 assert(conversation_add_message("user","移行前の会話")>0)
 assert(conversation_add_message("assistant","移行前の返事")>0)
 assert(execute("DROP TABLE continuity_revisions; PRAGMA user_version=3"))
 conversation_close()
 assert(conversation_init(c))
 testing.expect_value(t,scalar("PRAGMA user_version"),7)
 testing.expect_value(t,conversation_message_count(),2)
 assert(conversation_apply_job(1,CONTINUITY_FIXTURE))
 assert(conversation_add_message("user","後からの話")>0)
 assert(conversation_add_message("assistant","新しい返事")>0)
 bad_scope,replaced:=strings.replace_all(string(CONTINUITY_FIXTURE),`"real"`,`"unknown"`)
 assert(replaced)
 defer delete(bad_scope)
 payload:=strings.clone_to_cstring(bad_scope)
 defer delete(payload)
 testing.expect(t,!conversation_apply_job(2,payload))
 testing.expect_value(t,scalar("SELECT count(*) FROM continuity_revisions"),1)
 testing.expect(t,strings.contains(string(conversation_context("無関係")),`"through_id":2`))
 testing.expect(t,strings.contains(string(conversation_pending_job()),`"id":2`))
}

@(test)
continuity_active_original_precedes_newer_episode_context :: proc(t: ^testing.T) {
 dir,e:=os.make_directory_temp("","conversation-continuity-priority-*",context.allocator)
 assert(e==nil)
 defer delete(dir)
 defer os.remove_all(dir)
 c:=strings.clone_to_cstring(dir)
 defer delete(c)
 defer conversation_close()
 assert(conversation_init(c))
 padding,padding_e:=strings.repeat("あ",1800)
 assert(padding_e==nil)
 defer delete(padding)
 original:=strings.concatenate({"候補の条件は土曜の金沢。",padding})
 defer delete(original)
 text:=strings.clone_to_cstring(original)
 defer delete(text)
 padding_c:=strings.clone_to_cstring(padding)
 defer delete(padding_c)
 for i in 0..<40 {
  assert(conversation_add_message("user",text if i==0 else padding_c)>0)
  assert(conversation_add_message("assistant",padding_c)>0)
  if i==0 do assert(conversation_apply_job(1,`{"memories":[],"continuity":{"threads":[{"key":"trip","status":"active","text":"候補の条件を相談中","source_ids":[1]}],"episodes":[]}}`))
 }
 state :: `{"memories":[],"continuity":{"threads":[{"key":"trip","status":"active","text":"候補の条件を相談中","source_ids":[1]}],"episodes":[{"key":"newer","text":"新しい出来事","emotion":"","scene":"","scope":"real","source_ids":[10]}]}}`
 for job:i64=2;job<5;job+=1 { assert(conversation_apply_job(job,`{"memories":[]}`)) }
 assert(conversation_apply_job(5,state),string(conversation_error()))
 output:=string(conversation_context("二つ目"))
 testing.expect(t,strings.contains(output,"候補の条件は土曜の金沢。"),"The oldest active thread's direct source must outrank newer episodes and surrounding messages.")
 testing.expect(t,strings.contains(string(conversation_context_semantic("二つ目","[]")),"候補の条件は土曜の金沢。"),"Reply context must retain active thread evidence outside its recent window.")
}
