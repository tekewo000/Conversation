package conversation

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "core:time"
import "base:runtime"

// Run the same public retrieval path with and without an embedding candidate.
// Check individual JSON sections: seeing text in an unrelated excerpt is not recall.
@(test)
longitudinal_recall :: proc(t:^testing.T) {
 dir,e:=os.make_directory_temp("","conversation-recall-*",context.allocator)
 assert(e==nil)
 defer delete(dir)
 defer os.remove_all(dir)
 path:=strings.clone_to_cstring(dir)
 defer delete(path)
 defer conversation_close()
 assert(conversation_init(path))
 turn :: proc(user,answer,payload:cstring) {
  assert(conversation_add_message("user",user)>0)
  assert(conversation_add_message("assistant",answer)>0)
  assert(conversation_apply_job(scalar("SELECT max(id) FROM jobs"),payload),string(conversation_error()))
 }
 turn("名前は藍。いつも飲むのは紅茶。","覚えたよ",`{"memories":[{"kind":"fact","subject":"user","key":"name","text":"名前は藍","scope":"real","certainty":"explicit","source_ids":[1]},{"kind":"fact","subject":"user","key":"drink","text":"いつも飲むのは紅茶","scope":"real","certainty":"explicit","source_ids":[1]}]}`)
 turn("今の名前は葵。いつも飲むのは緑茶。","うん",`{"memories":[{"kind":"fact","subject":"user","key":"name","text":"名前は葵","scope":"real","certainty":"explicit","source_ids":[3],"supersedes_id":1},{"kind":"fact","subject":"user","key":"drink","text":"いつも飲むのは緑茶","scope":"real","certainty":"explicit","source_ids":[3],"supersedes_id":2}]}`)
 turn("あの光をずっと忘れないよ。","川辺できれいだったね",`{"memories":[{"kind":"event","subject":"quote","key":"光の言葉","text":"大切な言葉","scope":"shared","certainty":"explicit","source_ids":[5]},{"kind":"event","subject":"quote","key":"別世界","text":"劇中の台詞","scope":"fiction","certainty":"explicit","source_ids":[5]}],"continuity_delta":{"episodes":[{"key":"夏祭り","text":"二人で川辺の花火を見た","emotion":"嬉しい","scene":"夏の川辺","scope":"shared","source_ids":[5,6]}]}}`)
 turn("宿はどちらにしよう","予算を見よう",`{"memories":[],"continuity_delta":{"threads":[{"key":"京都旅行","status":"paused","text":"京都旅行の宿は駅前、露天の順。予算待ち","source_ids":[7,8]}]}}`)
 for i in 0..<8 {
  data:=fmt.caprintf(`{{"memories":[],"continuity_delta":{{"threads":[{{"key":"other%d","status":"active","text":"雑談%d","source_ids":[%d]}}]}}}}`,i,i,9+2*i)
  defer delete(data)
  turn("雑談","うん",data)
 }
 for _ in 0..<40 { turn("別件","そうだね",`{"memories":[]}`) }
 conversation_close()
 assert(conversation_init(path))
 field :: proc(q,section:cstring,ids:cstring="[]") -> string {
  context=runtime.default_context()
  value:=conversation_context_semantic(q,ids)
  assert(value!=nil,string(conversation_error()))
  copy:=strings.clone(string(value))
  defer delete(copy)
  return string(json_query("SELECT coalesce(json_extract(?1,?2),'')",copy,section))
 }
 check :: proc(t:^testing.T,label:string,ok:bool) {
  fmt.printf("Recall: %s = %t\n",label,ok)
  when !#config(RECALL_REPORT_ONLY,false) do testing.expect(t,ok,label)
 }
 names:=field("今の名前は？","$.memories")
 check(t,"current name",strings.contains(names,"名前は葵") && !strings.contains(names,"名前は藍"))
 drinks:=field("いつも飲むのは？","$.memories")
 check(t,"current drink",strings.contains(drinks,"緑茶") && !strings.contains(drinks,"紅茶"))
 check(t,"previous name",strings.contains(field("以前の名前は？","$.memories"),"名前は藍"))
 check(t,"resume after eviction",strings.contains(field("京都旅行の続き","$.recalled_threads"),"予算待ち"))
 check(t,"thread evidence",strings.contains(field("京都旅行の続き","$.messages"),"宿はどちらにしよう"))
 check(t,"associated quote",strings.contains(field("夏祭り","$.quotes"),"あの光をずっと忘れないよ。"))
 check(t,"semantic association",strings.contains(field("festival","$.quotes","[7]"),"あの光をずっと忘れないよ。"))
 check(t,"scope isolation",!strings.contains(field("夏祭り","$.memories"),"劇中の台詞"))
 check(t,"no unrelated recall",field("xyzzy","$.memories")=="[]")
 start:=time.tick_now()
 for _ in 0..<20 { assert(conversation_context_semantic("夏祭り","[]")!=nil) }
 fmt.printf("Recall: mean of 20 local queries = %.2f ms\n",time.duration_milliseconds(time.tick_since(start))/20)

 // A resumed topic can reuse its own evidence but cannot borrow another's.
 assert(conversation_add_message("user","駅前に決めたよ")==105)
 assert(conversation_add_message("assistant","了解")==106)
 assert(!conversation_apply_job(53,`{"memories":[],"continuity_delta":{"threads":[{"key":"無関係","status":"active","text":"別件","source_ids":[7,105]}]}}`))
 assert(conversation_apply_job(53,`{"memories":[],"continuity_delta":{"threads":[{"key":"京都旅行","status":"resolved","text":"京都旅行は駅前に決定","source_ids":[7,105]}]}}`),string(conversation_error()))
 check(t,"resolution replaces paused",strings.contains(field("京都旅行","$.recalled_threads"),"駅前に決定"))
 check(t,"no stale thread",!strings.contains(field("京都旅行","$.recalled_threads"),"予算待ち"))
 turn("港にまた来た","今日は快晴だ",`{"memories":[],"continuity_delta":{"episodes":[{"key":"再訪問","text":"また来た","emotion":"嬉しい","scene":"夏の川辺","scope":"shared","source_ids":[107]}]}}`)
 check(t,"same scene to original quote",strings.contains(field("再訪問","$.quotes"),"あの光をずっと忘れないよ。"))
 turn("お芝居をしよう","本番だね",`{"memories":[],"continuity_delta":{"episodes":[{"key":"舞台稽古","text":"創作","emotion":"嬉しい","scene":"夏の川辺","scope":"fiction","source_ids":[109]}]}}`)
 check(t,"different scope, same scene",field("舞台稽古","$.quotes")=="[]")
 archived:=strings.clone_to_cstring(string(conversation_archive_delta(0)))
 defer delete(archived)
 other:=fmt.caprintf("%s/other",dir)
 defer delete(other)
 assert(conversation_init(other))
 check(t,"person switch",field("京都旅行","$.recalled_threads")=="[]")
 assert(conversation_apply_archive(archived),string(conversation_error()))
 check(t,"restore displaced resolution",strings.contains(field("京都旅行","$.recalled_threads"),"駅前に決定"))
 // Simulate upgrade from an existing store without the projection.
 assert(execute("DROP TRIGGER thread_revision; DROP TABLE thread_index; DROP TABLE thread_fts"))
 assert(conversation_init(other),string(conversation_error()))
 check(t,"reindex revisions",strings.contains(field("京都旅行","$.recalled_threads"),"駅前に決定"))
 check(t,"reindex all topics",scalar("SELECT count(*) FROM thread_index")==9)
}
