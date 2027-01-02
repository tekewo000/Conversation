package conversation
import "core:os"
import "core:strings"
import "core:testing"
import "core:fmt"
import "core:time"
import "core:encoding/json"

@(test)
backlog_batches_preserve_sources_progress_atomicity_and_archive_replay :: proc(t: ^testing.T) {
 dir,e:=os.make_directory_temp("","conversation-backlog-*",context.allocator)
 assert(e==nil)
 defer delete(dir)
 defer os.remove_all(dir)
 c:=strings.clone_to_cstring(dir)
 defer delete(c)
 defer conversation_close()
 assert(conversation_init(c))
 for _ in 0..<20 {
  assert(conversation_add_message("user","昔の会話を順番に整理する")>0)
  assert(conversation_add_message("assistant","原文を残して整理する")>0)
 }
 {
 raw:=string(conversation_pending_job())
 pending,ok:=parse_json(transmute([]byte)raw)
 assert(ok)
 defer json.destroy_value(pending)
 batch:=pending.(json.Object)
 testing.expect_value(t,i64(batch["id"].(json.Integer)),20)
 testing.expect_value(t,i64(batch["first_job_id"].(json.Integer)),1)
 rows:=batch["messages"].(json.Array)
 testing.expect_value(t,len(rows),40)
 testing.expect_value(t,i64(rows[0].(json.Object)["id"].(json.Integer)),1)
 testing.expect_value(t,i64(rows[39].(json.Object)["id"].(json.Integer)),40)
 }
 testing.expect(t,!conversation_apply_job(8,`{"memories":[],"first_job_id":2}`),"A batch must not skip the oldest pending work.")
 testing.expect(t,!conversation_apply_job(20,`{"memories":[],"first_job_id":0}`),"A batch must have a saved starting job.")
 bad :: `{"memories":[],"first_job_id":1,"continuity":{"threads":[],"episodes":[{"key":"home","text":"家で相談した","emotion":"","scene":"初日の家","scope":"shared","source_ids":[41]}]}}`
 testing.expect(t,!conversation_apply_job(8,bad))
 testing.expect_value(t,scalar("SELECT count(*) FROM jobs WHERE processed=0"),20)
 testing.expect_value(t,scalar("SELECT count(*) FROM jobs"),20)
 good :: `{"memories":[],"first_job_id":1,"continuity":{"threads":[],"episodes":[{"key":"home","text":"家で相談した","emotion":"","scene":"初日の家","scope":"shared","source_ids":[1,16]}]}}`
 assert(conversation_apply_job(8,good),string(conversation_error()))
 assert(conversation_apply_job(8,good),string(conversation_error()))
 testing.expect_value(t,scalar("SELECT count(*) FROM jobs WHERE processed=0"),12)
 testing.expect_value(t,scalar("SELECT count(*) FROM jobs"),21)
 testing.expect_value(t,conversation_memory_count(),1)
 testing.expect(t,strings.contains(string(conversation_pending_job()),`"id":20`))
 {
 raw:=string(conversation_context("unrelated"))
 output,context_ok:=parse_json(transmute([]byte)raw)
 assert(context_ok)
 defer json.destroy_value(output)
 progress:=output.(json.Object)["memory_progress"].(json.Object)
 testing.expect_value(t,i64(progress["processed_messages"].(json.Integer)),16)
 testing.expect_value(t,i64(progress["total_messages"].(json.Integer)),40)
 }
 delta:=strings.clone_to_cstring(string(conversation_archive_delta(0)))
 defer delete(delta)
 conversation_close()
 target,e2:=os.make_directory_temp("","conversation-backlog-replay-*",context.allocator)
 assert(e2==nil)
 defer delete(target)
 defer os.remove_all(target)
 destination:=strings.clone_to_cstring(target)
 defer delete(destination)
 assert(conversation_init(destination))
 assert(conversation_apply_archive(delta),string(conversation_error()))
 testing.expect_value(t,scalar("SELECT count(*) FROM jobs WHERE processed=0"),12)
 testing.expect_value(t,conversation_memory_count(),1)
 testing.expect(t,strings.contains(string(conversation_context("unrelated")),`"source_ids":[1,16]`))
 assert(conversation_apply_job(16,`{"memories":[],"first_job_id":9}`),string(conversation_error()))
 for _ in 0..<4 {
  assert(conversation_add_message("user","追いつく間にも会話が増える")>0)
  assert(conversation_add_message("assistant","新しい会話も順番を守る")>0)
 }
 testing.expect(t,strings.contains(string(conversation_pending_job()),`"id":26`))
 assert(conversation_apply_job(26,`{"memories":[],"first_job_id":17}`),string(conversation_error()))
 testing.expect_value(t,scalar("SELECT count(*) FROM jobs WHERE processed=0"),0)
 testing.expect_value(t,string(conversation_pending_job()),"{}")
 testing.expect(t,strings.contains(string(conversation_context("unrelated")),`"processed_messages":48`))
}

@(test)
short_term_context_keeps_thirty_exchanges_plus_current_input_with_escaped_long_text :: proc(t: ^testing.T) {
 dir,e:=os.make_directory_temp("","conversation-thirty-exchanges-*",context.allocator)
 assert(e==nil)
 defer delete(dir)
 defer os.remove_all(dir)
 c:=strings.clone_to_cstring(dir)
 defer delete(c)
 defer conversation_close()
 assert(conversation_init(c))
 body,e2:=strings.repeat("\x01",3000)
 assert(e2==nil)
 defer delete(body)
 assert(execute("BEGIN IMMEDIATE"))
 for _ in 0..<45 {
  assert(insert_message("user",body)>0)
  assert(insert_message("assistant",body)>0)
 }
 assert(enqueue_uncovered())
 assert(execute("COMMIT"))
 assert(conversation_add_message("user","今回の入力は全文")>0)
 conversation_close()
 assert(conversation_init(c))
 output:=string(conversation_context("unmatched"))
 root,ok:=parse_json(transmute([]byte)output,8)
 assert(ok)
 defer json.destroy_value(root)
 rows:=root.(json.Object)["messages"].(json.Array)
 testing.expect_value(t,len(rows),61)
 testing.expect_value(t,i64(rows[0].(json.Object)["id"].(json.Integer)),31)
 testing.expect_value(t,i64(rows[len(rows)-1].(json.Object)["id"].(json.Integer)),91)
 testing.expect(t,bool(rows[0].(json.Object)["truncated"].(json.Boolean)))
 testing.expect_value(t,string(rows[len(rows)-1].(json.Object)["content"].(json.String)),"今回の入力は全文")
 testing.expect(t,len(output)<800000,"Escaped long history must remain bounded while retaining every selected turn.")
 reply:=string(conversation_context_semantic("unmatched","[]"))
 compact,valid:=parse_json(transmute([]byte)reply,8)
 assert(valid)
 defer json.destroy_value(compact)
 recent:=compact.(json.Object)["messages"].(json.Array)
 // For N=91, block-aligned anchor is 1 + ((91-61)/20)*20 = 21 -> 71 messages (21..91).
 if !testing.expect_value(t,len(recent),71) do return
 testing.expect_value(t,i64(recent[0].(json.Object)["id"].(json.Integer)),21)
 testing.expect_value(t,i64(recent[70].(json.Object)["id"].(json.Integer)),91)
}

@(test)
sqlite_durable_jobs_validation_and_paging :: proc(t: ^testing.T) {
 dir, e := os.make_directory_temp("", "conversation-sqlite-*", context.allocator)
 assert(e == nil)
 defer delete(dir)
 defer os.remove_all(dir)
 c := strings.clone_to_cstring(dir)
 defer delete(c)
 defer conversation_close()
 assert(conversation_init(c))
 assert(!conversation_send(" \n"))
 assert(conversation_add_message("system", "bad") == 0)
 assert(conversation_add_message("user", "私は東京に住む") == 1)
 assert(conversation_add_message("assistant", "東京ですね") == 2)
 assert(strings.contains(string(conversation_pending_job()), "東京"))
 good :: `{"memories":[{"kind":"fact","subject":"user","key":"home","text":"東京","scope":"real","certainty":"explicit","source_ids":[1]}]}`
 bad :: `{"memories":[{"kind":"fact","subject":"user","key":"home","text":"future","scope":"real","certainty":"explicit","source_ids":[3]}]}`
 assert(!conversation_apply_job(1, bad))
 assert(conversation_memory_count() == 0)
 assert(conversation_apply_job(1, good))
 assert(conversation_apply_job(1, good))
 assert(conversation_memory_count() == 1)
 assert(conversation_add_message("user", "京都へ引っ越した") == 3)
 assert(conversation_add_message("assistant", "了解") == 4)
 cross :: `{"memories":[{"kind":"interpretation","subject":"user","key":"home","text":"京都かも","scope":"real","certainty":"inferred","source_ids":[3],"supersedes_id":1}]}`
 assert(!conversation_apply_job(2, cross))
 inferred_fact :: `{"memories":[{"kind":"fact","subject":"user","key":"home","text":"京都かも","scope":"real","certainty":"inferred","source_ids":[3],"supersedes_id":1}]}`
 assert(!conversation_apply_job(2,inferred_fact))
 assert(conversation_memory_count() == 1)
 updated :: `{"memories":[{"kind":"fact","subject":"user","key":"home","text":"京都","scope":"real","certainty":"explicit","source_ids":[3],"supersedes_id":1,"valid_from":"2026-11-13"}]}`
 assert(conversation_apply_job(2, updated))
 testing.expect_value(t, conversation_memory_count(), 2)
 result := string(conversation_memories("home"))
 assert(strings.contains(result, "京都") && strings.contains(result, "source_ids"))
 past := string(conversation_context("以前の東京"))
 assert(strings.contains(past,`"current":false`) && strings.contains(past,"東京"))
 conversation_close()
 assert(conversation_init(c))
 assert(conversation_message_count() == 4)
 assert(conversation_memory_count() == 2)
 assert(conversation_load_window(1, 2))
 assert(conversation_message_text(0) == nil)
 assert(conversation_message_id(1) == 2)
 assert(conversation_message_text(3) == nil)
 assert(!conversation_load_window(0, 81))
 assert(conversation_export(c))
 manifest:=strings.concatenate({dir,"/metadata.json"})
 defer delete(manifest)
 bytes,export_e:=os.read_entire_file(manifest,context.allocator)
 defer delete(bytes)
 assert(export_e==nil && strings.contains(string(bytes),`"snapshot":"snapshot-`))
}

@(test)
legacy_migration_preserves_file_and_enqueues_once :: proc(t: ^testing.T) {
 dir, e := os.make_directory_temp("", "conversation-migrate-*", context.allocator)
 assert(e == nil)
 defer delete(dir)
 defer os.remove_all(dir)
 path := strings.concatenate({dir, "/notebook.json"})
 defer delete(path)
 old :: `{"version":1,"messages":["昔の記憶","次の文"],"memories":[0]}`
 assert(os.write_entire_file(path, old) == nil)
 c := strings.clone_to_cstring(dir)
 defer delete(c)
 defer conversation_close()
 assert(conversation_init(c))
 assert(conversation_message_count() == 2)
 assert(conversation_memory_count() == 1)
 assert(strings.contains(string(conversation_pending_job()), "昔の記憶"))
 conversation_close()
 assert(conversation_init(c))
 assert(conversation_message_count() == 2)
 data, read_e := os.read_entire_file(path, context.allocator)
 defer delete(data)
 assert(read_e == nil && string(data) == old)
 testing.expect(t, true)
}

@(test)
large_history_restart_is_bounded_and_uses_incremental_storage :: proc(t: ^testing.T) {
 dir,e:=os.make_directory_temp("","conversation-large-*",context.allocator)
 assert(e==nil)
 defer delete(dir)
 defer os.remove_all(dir)
 c:=strings.clone_to_cstring(dir)
 defer delete(c)
 defer conversation_close()
 assert(conversation_init(c))
 // Fixture loading is one transaction; the public append path is separately exercised below.
 assert(execute("BEGIN IMMEDIATE"))
 for _ in 0..<20000 { assert(insert_message("user","古い会話。東京。")>0) }
 assert(enqueue_uncovered())
 assert(execute("COMMIT"))
 conversation_close()
 assert(conversation_init(c))
 testing.expect_value(t,conversation_message_count(),20000)
 testing.expect_value(t,len(cache),80)
 assert(conversation_message_text(0)==nil)
 assert(conversation_load_window(0,1))
 assert(string(conversation_message_text(0))=="古い会話。東京。")
 assert(conversation_add_message("assistant","増分保存") == 20001)
 conversation_close()
 assert(conversation_init(c))
 assert(conversation_message_count()==20001)
 assert(len(cache)<=80)
 assert(len(string(conversation_pending_job()))<300000)
 assert(len(string(conversation_context("昔の東京")))<=65536)
 assert(conversation_export(c))
 assert(execute("PRAGMA query_only=ON"))
 testing.expect_value(t,conversation_add_message("user","write must fail"),0)
 testing.expect_value(t,conversation_message_count(),20001)
 assert(execute("PRAGMA query_only=OFF"))
}

@(test)
escaped_source_snippets_keep_job_and_context_byte_budgets :: proc(t: ^testing.T) {
 dir,e:=os.make_directory_temp("","conversation-budget-*",context.allocator)
 assert(e==nil)
 defer delete(dir)
 defer os.remove_all(dir)
 c:=strings.clone_to_cstring(dir)
 defer delete(c)
 defer conversation_close()
 assert(conversation_init(c))
 bytes:=make([]byte,65536)
 defer delete(bytes)
 for &ch in bytes do ch=1
 bytes[0]='a'
 text:=strings.clone_to_cstring(string(bytes))
 defer delete(text)
 for _ in 0..<20 { assert(conversation_add_message("user",text)>0) }
 assert(conversation_add_message("assistant","ready")>0)
 testing.expect(t,!conversation_apply_job(scalar("SELECT max(id) FROM jobs"),`{"memories":[],"first_job_id":1}`),"Oversized combined input must leave the original jobs pending.")
 testing.expect_value(t,scalar("SELECT count(*) FROM jobs WHERE processed=1"),0)
 for job:i64=1;job<=21;job+=1 {
  output:=string(conversation_pending_job())
  assert(len(output)<=300000)
  if output=="{}" do break
  assert(strings.contains(output,`"truncated":true`))
  assert(conversation_apply_job(job,`{"memories":[]}`))
 }
 testing.expect(t,len(string(conversation_context("a")))<=800000)
}

@(test)
relevant_quote_keeps_the_complete_original_turn :: proc(t: ^testing.T) {
 dir,e:=os.make_directory_temp("","conversation-quote-*",context.allocator)
 assert(e==nil)
 defer delete(dir)
 defer os.remove_all(dir)
 c:=strings.clone_to_cstring(dir)
 defer delete(c)
 defer conversation_close()
 assert(conversation_init(c))
 filler:=strings.repeat("あ",2500)
 defer delete(filler)
 full:=fmt.aprintf("『青葉珈琲』で言ったこと。\n%s\n　最後の一字まで、覚えてて！",filler)
 defer delete(full)
 full_c:=strings.clone_to_cstring(full)
 defer delete(full_c)
 assert(conversation_add_message("user",full_c)==1)
 assert(conversation_add_message("assistant","うん、覚えておくよ。") == 2)
 assert(conversation_apply_job(1,`{"memories":[{"kind":"event","actor":"user","subject":"quote","key":"青葉珈琲","text":"青葉珈琲で交わした大切な言葉","scope":"shared","certainty":"explicit","source_ids":[1]}]}`),string(conversation_error()))
 for _ in 0..<32 {
  assert(conversation_add_message("user","今日は晴れ")>0)
  assert(conversation_add_message("assistant","散歩日和だね")>0)
 }
 cases := [?]struct{query,candidates:cstring,expected:int}{
  {"青葉珈琲",nil,1},
  {"qzxvjjk","[1]",1},
  {"qzxvjjk","[]",0},
 }
 for tc in cases {
  raw:=string(conversation_context(tc.query) if tc.candidates==nil else conversation_context_semantic(tc.query,tc.candidates))
  result,ok:=parse_json(transmute([]byte)raw)
  assert(ok)
  defer json.destroy_value(result)
  quotes,has_quotes:=result.(json.Object)["quotes"].(json.Array)
  if !testing.expect(t,has_quotes,"Reply context must expose complete source quotes.") do return
  if !testing.expect_value(t,len(quotes),tc.expected) do return
  if tc.expected==0 do continue
  quote:=quotes[0].(json.Object)
  testing.expect_value(t,i64(quote["id"].(json.Integer)),1)
  testing.expect_value(t,string(quote["content"].(json.String)),full)
 }
}

@(test)
promise_versions_and_partial_job_rollback :: proc(t: ^testing.T) {
 dir,e:=os.make_directory_temp("","conversation-promise-*",context.allocator)
 assert(e==nil)
 defer delete(dir)
 defer os.remove_all(dir)
 c:=strings.clone_to_cstring(dir)
 defer delete(c)
 defer conversation_close()
 assert(conversation_init(c))
 assert(conversation_add_message("user","明日、電話をかける")>0)
 assert(conversation_add_message("assistant","約束を覚えた")>0)
 partial :: `{"memories":[{"kind":"promise","subject":"user","key":"call","text":"電話する","scope":"real","certainty":"explicit","source_ids":[1]},{"kind":"fact","subject":"user","key":"bad","text":"fail","scope":"real","certainty":"explicit","source_ids":[999]}]}`
 assert(!conversation_apply_job(1,partial))
 assert(conversation_memory_count()==0)
 assert(strings.contains(string(conversation_pending_job()),`"id":1`))
 good :: `{"memories":[{"kind":"promise","subject":"user","key":"call","text":"電話する","scope":"real","certainty":"explicit","source_ids":[1]}]}`
 assert(conversation_apply_job(1,good))
 assert(conversation_add_message("user","電話は済んだ")>0)
 assert(conversation_add_message("assistant","完了ですね")>0)
 completed :: `{"memories":[{"kind":"promise","subject":"user","key":"call","text":"電話済み","scope":"real","certainty":"explicit","status":"fulfilled","supersedes_id":1,"source_ids":[3]}]}`
 assert(conversation_apply_job(2,completed))
 result:=string(conversation_memories("電話"))
 assert(strings.contains(result,"fulfilled") && strings.contains(result,`"supersedes_id":1`))
 testing.expect_value(t,conversation_memory_count(),2)
 // Malformed/untrusted values cannot mark a later job processed.
 assert(conversation_add_message("assistant","another")>0)
 invalid:=[]cstring{`{"memories":[{"kind":"fact","subject":"u","key":"k","text":"v","scope":"fiction","certainty":"explicit","source_ids":[]}]}`,`{"memories":[{"kind":"interpretation","subject":"u","key":"k","text":"v","scope":"real","certainty":"explicit","source_ids":[1]}]}`,`{"memories":[{"kind":"event","subject":"u","key":"k","text":"v","scope":"real","certainty":"explicit","source_ids":[1],"valid_from":"2026-02-31"}]}`,`{"memories":[`, `{"memories":[],"unknown":true}`}
 for value in invalid { assert(!conversation_apply_job(3,value)) }
 assert(conversation_apply_job(3,`{"memories":[]}`))
}

@(test)
fts_search_uses_incremental_virtual_indexes :: proc(t: ^testing.T) {
 dir,e:=os.make_directory_temp("","conversation-index-*",context.allocator)
 assert(e==nil)
 defer delete(dir)
 defer os.remove_all(dir)
 c:=strings.clone_to_cstring(dir)
 defer delete(c)
 defer conversation_close()
 assert(conversation_init(c))
 // This historical source has no extracted memory and is far outside recent context.
 assert(conversation_add_message("user","山梨県の図書館で会った")>0)
 assert(conversation_add_message("assistant","覚えた")>0)
 assert(execute("BEGIN IMMEDIATE"))
 for _ in 0..<20000 { assert(insert_message("user","unrelated source")>0) }
 assert(execute(`WITH RECURSIVE n(i) AS (VALUES(1) UNION ALL SELECT i+1 FROM n WHERE i<20000) INSERT INTO memories(kind,actor,subject,key,text,scope,certainty,valid_from) SELECT 'fact','user','fixture','topic-'||i,'unrelated note','real','explicit','2026-11-13' FROM n; INSERT INTO memory_sources SELECT id,1 FROM memories;`))
 assert(execute("COMMIT"))
 output:=string(conversation_context("図書館"))
 testing.expect(t,strings.contains(output,"山梨県"))
 testing.expect(t,strings.contains(string(conversation_context_semantic("図書館","[]")),"山梨県"),"The smaller reply window must retain old FTS hits without semantic candidates.")
 plan:=prepare("EXPLAIN QUERY PLAN SELECT rowid FROM memories_fts WHERE memories_fts MATCH ?1 ORDER BY rank LIMIT 30")
 assert(plan!=nil)
 defer sqlite3_finalize(plan)
 assert(bind_text(plan,1,`"absent"`))
 virtual_index:=false
 for sqlite3_step(plan)==100 {
  if strings.contains(string(sqlite3_column_text(plan,3)),"VIRTUAL TABLE INDEX") do virtual_index=true
 }
 testing.expect(t,virtual_index)
 started:=time.now()
 for _ in 0..<100 {
  assert(string(conversation_memories("qzxvjjk"))==`{"memories":[]}`)
  assert(conversation_context("qzxvjjk")!=nil)
 }
 elapsed:=time.since(started)
 fmt.println("FTS absent-term 100 memory+context queries / 20000 memories + 20002 messages:",elapsed)
 testing.expect(t,elapsed<5*time.Second)
 message_index,memory_index:=false,false
 scans:i32
 for sql in ([2]cstring{RANK_MEMORIES,CONTEXT_JSON}) {
  full_sql:=fmt.aprintf("EXPLAIN QUERY PLAN %s",string(sql))
  csql:=strings.clone_to_cstring(full_sql)
  defer delete(csql)
  delete(full_sql)
  full:=prepare(csql)
  assert(full!=nil)
  defer sqlite3_finalize(full)
  assert(bind_text(full,1,"absent") && bind_text(full,2,`"abs" OR "bse" OR "sen" OR "ent"`))
  for sqlite3_step(full)==100 {
   detail:=string(sqlite3_column_text(full,3))
   if strings.contains(detail,"messages_fts VIRTUAL TABLE INDEX") do message_index=true
   if strings.contains(detail,"memories_fts VIRTUAL TABLE INDEX") do memory_index=true
   testing.expect(t,!strings.contains(detail,"SCAN m ") && detail!="SCAN m")
  }
  budget_stmt:=prepare(sql)
  assert(budget_stmt!=nil)
  defer sqlite3_finalize(budget_stmt)
  assert(bind_text(budget_stmt,1,"qzxvjjk") && bind_text(budget_stmt,2,`"qzx" OR "zxv" OR "xvj" OR "vjj" OR "jjk"`))
  if sql==CONTEXT_JSON do assert(bind_text(budget_stmt,4,"[]"))
  assert(sqlite3_step(budget_stmt)==100)
  // SQLITE_STMTSTATUS_FULLSCAN_STEP: a hidden 20k-row scan cannot pass this bound.
  scans+=sqlite3_stmt_status(budget_stmt,1,0)
 }
 testing.expect(t,message_index && memory_index)
 testing.expect(t,scans<5000)
 // MATCH operators and quotes are literal user text, never a raw FTS expression.
 assert(conversation_context(`" OR * NOT (query)`)!=nil)
}

@(test)
profile_facts_follow_explicit_self_disclosure :: proc(t: ^testing.T) {
 dir,e:=os.make_directory_temp("","conversation-profile-*_",context.allocator)
 assert(e==nil)
 defer delete(dir)
 defer os.remove_all(dir)
 c:=strings.clone_to_cstring(dir)
 defer delete(c)
 defer conversation_close()
 assert(conversation_init(c))
 assert(conversation_import_person(`{"person_id":"11111111-1111-4111-8111-111111111111","name":"葵","profile":"身長: 164 cm","source_md":"hello","source_sha256":"2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824","seeds":[{"kind":"fact","actor":"friend","subject":"friend","key":"profile/身長","text":"引き継ぎ資料に記載（区分未指定）: 身長: 164 cm","scope":"shared","certainty":"explicit","section":"基本プロフィール"}]}`))
 testing.expect(t,strings.contains(string(conversation_context("")),`"label":"身長","value":"164 cm"`))
 assert(conversation_add_message("user","身長は？")==1)
 assert(conversation_add_message("assistant","身長は165 cmだよ")==2)
 invalid:cstring=`{"memories":[{"kind":"fact","actor":"assistant","subject":"friend","key":"profile/身長","text":"170 cm","scope":"shared","certainty":"explicit","source_ids":[1]}]}`
 if !testing.expect(t,!conversation_apply_job(1,invalid)) do return
 assert(conversation_apply_job(1,`{"memories":[{"kind":"fact","actor":"assistant","subject":"friend","key":"profile/身長","text":"165 cm","scope":"shared","certainty":"explicit","source_ids":[2]}]}`))
 assert(conversation_add_message("user","今も同じ？")==3)
 assert(conversation_add_message("assistant","測り直したら166 cmだった")==4)
 assert(conversation_apply_job(2,`{"memories":[{"kind":"fact","actor":"assistant","subject":"friend","key":"profile/身長","text":"166 cm","scope":"shared","certainty":"explicit","source_ids":[4]}]}`))
 conversation_close()
 assert(conversation_init(c))
 output:=conversation_context("まったく別の話")
 parsed,ok:=parse_json(transmute([]byte)string(output),16)
 assert(ok)
 defer json.destroy_value(parsed)
 facts,available:=parsed.(json.Object)["profile_facts"].(json.Array)
 if !testing.expect(t,available && len(facts)==1) do return
 fact:=facts[0].(json.Object)
 testing.expect_value(t,string(fact["value"].(json.String)),"166 cm")
 testing.expect_value(t,string(fact["source"].(json.String)),"測り直したら166 cmだった")
 testing.expect_value(t,scalar("SELECT count(*) FROM memories WHERE key='profile/身長' AND supersedes_id IS NOT NULL"),2)
}

@(test)
database_version_and_missing_marker_fail_closed :: proc(t: ^testing.T) {
 dir,e:=os.make_directory_temp("","conversation-schema-*",context.allocator)
 assert(e==nil)
 defer delete(dir)
 defer os.remove_all(dir)
 c:=strings.clone_to_cstring(dir)
 defer delete(c)
 defer conversation_close()
 assert(conversation_init(c))
 assert(conversation_add_message("user","existing durable row")>0)
 assert(execute("PRAGMA user_version=999"))
 conversation_close()
 testing.expect(t,!conversation_init(c))
 path:=strings.concatenate({dir,"/conversation.sqlite3"})
 defer delete(path)
 cpath:=strings.clone_to_cstring(path)
 defer delete(cpath)
 assert(sqlite3_open_v2(cpath,&db,6,nil)==0)
 assert(execute("PRAGMA user_version=1; DELETE FROM meta WHERE key='initialized'"))
 sqlite3_close(db)
 db=nil
 legacy:=strings.concatenate({dir,"/notebook.json"})
 defer delete(legacy)
 assert(os.write_entire_file(legacy,`{"version":1,"messages":["must not import"],"memories":[0]}`)==nil)
 testing.expect(t,!conversation_init(c))
 assert(sqlite3_open_v2(cpath,&db,6,nil)==0)
 testing.expect_value(t,scalar("SELECT count(*) FROM messages"),1)
 sqlite3_close(db)
 db=nil
}
