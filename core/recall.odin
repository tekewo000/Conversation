package conversation

import "core:encoding/json"

// Like the result buffer, this belongs to the single store under storeGate.
// Reuse the compiled plan only. In particular ?3 must be NULL on non-reply reads.
rank_stmt,context_stmt: Statement

// Split ranking from evidence assembly to stay inside SQLCipher's subquery
// limit. Keep the first cursor active so both reads use one SQLite snapshot.
read_context :: proc(text:string,match:cstring,candidates:cstring=nil) -> cstring {
 if rank_stmt==nil do rank_stmt=prepare(RANK_MEMORIES)
 if context_stmt==nil do context_stmt=prepare(CONTEXT_JSON)
 if rank_stmt==nil || context_stmt==nil do return nil
 defer {
  for stmt in ([2]Statement{rank_stmt,context_stmt}) {
   sqlite3_reset(stmt)
   sqlite3_clear_bindings(stmt)
  }
 }
 for stmt in ([2]Statement{rank_stmt,context_stmt}) {
  if !bind_text(stmt,1,text) || !bind_text(stmt,2,string(match)) do return nil
  if candidates!=nil && !bind_text(stmt,3,string(candidates)) do return nil
 }
 if sqlite3_step(rank_stmt)!=100 { fail("Could not rank memories."); return nil }
 if !bind_text(context_stmt,4,string(sqlite3_column_text(rank_stmt,0))) do return nil
 if sqlite3_step(context_stmt)!=100 { fail("Could not read recall context."); return nil }
 return result_text(sqlite3_column_text(context_stmt,0))
}

save_displaced_threads :: proc(through:i64,delta,state:string) -> bool {
 rows:=prepare(`SELECT j.value FROM json_each(?1,'$.threads') j WHERE NOT EXISTS(
  SELECT 1 FROM json_each(?2,'$.threads') k WHERE json_extract(k.value,'$.key')=json_extract(j.value,'$.key'))`)
 if rows==nil do return false
 defer sqlite3_finalize(rows)
 if !bind_text(rows,1,delta) || !bind_text(rows,2,state) do return false
 for {
  step:=sqlite3_step(rows)
  if step==101 do return true
  if step!=100 do return false
  item:=string(sqlite3_column_text(rows,0))
  // The payload was validated in continuity_revision_valid before pruning.
  stmt:=prepare(`INSERT INTO memories(job_id,kind,actor,subject,key,text,scope,certainty,valid_from)
   SELECT id,'event','conversation','thread','thread:'||json_extract(?2,'$.key'),
    json_extract(?2,'$.status')||char(10)||json_extract(?2,'$.text'),'shared','explicit',''
   FROM jobs WHERE end_id=?1 ORDER BY first_id LIMIT 1 RETURNING id`)
  if stmt==nil do return false
  saved:=bind_int(stmt,1,through) && bind_text(stmt,2,item) && sqlite3_step(stmt)==100
  id:=sqlite3_column_int64(stmt,0)
  sqlite3_finalize(stmt)
  if !saved || !archive_capture("memories",id) do return false
  parsed,ok:=parse_json(transmute([]byte)item)
  if !ok do return false
  defer json.destroy_value(parsed)
  for source in parsed.(json.Object)["source_ids"].(json.Array) {
   if !insert_source(id,i64(source.(json.Integer))) do return false
  }
 }
}

// A rebuildable projection of the immutable revisions, including pre-upgrade
// conversations. Replaying the same inserts from an archive runs the same trigger.
THREAD_UPSERT :: `
 ON CONFLICT(key) DO UPDATE SET entry=excluded.entry,through_id=excluded.through_id
 WHERE excluded.through_id>thread_index.through_id AND excluded.entry<>thread_index.entry;`

THREAD_RECORD :: `m.actor='conversation' AND m.subject='thread' AND m.ordinal IS NULL AND m.key LIKE 'thread:%'`

RECALL_SCHEMA :: `
CREATE INDEX IF NOT EXISTS sources_by_message ON memory_sources(message_id,memory_id);
CREATE INDEX IF NOT EXISTS jobs_end ON jobs(end_id,first_id);
CREATE INDEX IF NOT EXISTS episode_scene ON episode_nodes(json_extract(node,'$.scene'),memory_id DESC);
CREATE TABLE IF NOT EXISTS thread_index(key TEXT PRIMARY KEY,entry TEXT NOT NULL,through_id INTEGER NOT NULL);
CREATE INDEX IF NOT EXISTS thread_updated ON thread_index(through_id DESC);
CREATE VIRTUAL TABLE IF NOT EXISTS thread_fts USING fts5(key,text,tokenize='trigram');
CREATE TRIGGER IF NOT EXISTS thread_add AFTER INSERT ON thread_index BEGIN
 INSERT INTO thread_fts(rowid,key,text) VALUES(new.rowid,new.key,json_extract(new.entry,'$.text'));
END;
CREATE TRIGGER IF NOT EXISTS thread_change AFTER UPDATE ON thread_index BEGIN
 DELETE FROM thread_fts WHERE rowid=old.rowid;
 INSERT INTO thread_fts(rowid,key,text) VALUES(new.rowid,new.key,json_extract(new.entry,'$.text'));
END;
CREATE VIEW IF NOT EXISTS thread_changes AS
 SELECT r.through_id,json_extract(j.value,'$.key') AS key,j.value AS entry
 FROM continuity_revisions r,json_each(r.state,'$.threads') j
 UNION ALL
 SELECT j.end_id,substr(m.key,8),json_object('key',substr(m.key,8),
  'status',substr(m.text,1,instr(m.text,char(10))-1),'text',substr(m.text,instr(m.text,char(10))+1),
  'source_ids',json((SELECT json_group_array(message_id) FROM memory_sources WHERE memory_id=m.id)))
 FROM jobs j JOIN memories m ON m.job_id=j.id
 WHERE `+THREAD_RECORD+`;
CREATE TRIGGER IF NOT EXISTS thread_revision AFTER INSERT ON continuity_revisions BEGIN
 INSERT INTO thread_index(key,entry,through_id)
 SELECT key,entry,through_id FROM thread_changes WHERE through_id=new.through_id`+THREAD_UPSERT+`
END;
INSERT INTO thread_index(key,entry,through_id)
 SELECT key,entry,through_id FROM thread_changes
 WHERE NOT EXISTS(SELECT 1 FROM thread_index) ORDER BY through_id`+THREAD_UPSERT

// Keep an explicit past lookup separate from common words like 名前 and いつも.
HISTORY_INTENT :: `(instr(?1,'昔') OR instr(?1,'以前') OR instr(?1,'当時') OR instr(?1,'履歴')
 OR instr(?1,'かつて') OR instr(?1,'元の') OR instr(?1,'変わる前') OR instr(?1,'変更前')
 OR instr(replace(?1,'名前',''),'前の') OR instr(replace(?1,'名前',''),'前は')
 OR instr(?1,'いつから') OR instr(?1,'いつまで') OR instr(?1,'いつ変')
 OR instr(lower(?1),'history') OR instr(lower(?1),'previous') OR ?1 GLOB '*[0-9][0-9][0-9][0-9]-[0-9]*')`

// A short Japanese place or topic may have just two characters. Restrict
// substring fallback to recent topics, keeping older exact/FTS lookups indexed.
THREAD_HITS :: `thread_hits AS MATERIALIZED (
 SELECT rowid AS id,rank AS score FROM thread_fts WHERE thread_fts MATCH ?2 ORDER BY rank LIMIT 12
), thread_candidates AS (
 SELECT * FROM thread_hits
 UNION ALL SELECT rowid,-100.0 FROM thread_index WHERE key=?1
 UNION ALL SELECT rowid,0.0 FROM (SELECT rowid,key,entry FROM thread_index ORDER BY through_id DESC LIMIT 96) t
 WHERE length(?1)>=2 AND (instr(?1,t.key)>0 OR instr(json_extract(entry,'$.text'),?1)>0)
), recalled AS MATERIALIZED (
 SELECT t.entry,t.through_id,min(h.score) AS score FROM thread_candidates h JOIN thread_index t ON t.rowid=h.id
 WHERE NOT EXISTS(SELECT 1 FROM json_each((SELECT state FROM continuity_revisions ORDER BY id DESC LIMIT 1),'$.threads') x
                  WHERE json_extract(x.value,'$.key')=t.key)
 GROUP BY h.id ORDER BY score,t.through_id DESC,h.id DESC LIMIT 2
)`

// Follow only strong seeds. Connect the same scene's parent/children and
// source-linked quotations/promises, never crossing scope or using old versions.
ASSOCIATIONS :: `direct AS MATERIALIZED (
 SELECT id,sum(weight) AS weight FROM retrieval_hits GROUP BY id
), seeds AS MATERIALIZED (
 SELECT m.id,m.scope,d.weight FROM direct d CROSS JOIN memories m ON m.id=d.id
 JOIN memory_current c ON c.id=m.id
 WHERE ?3 IS NOT NULL AND (m.subject IN ('episode','quote') OR (m.kind='promise' AND m.status='active'))
 ORDER BY d.weight DESC,m.id DESC LIMIT 4
), nearby AS MATERIALIZED (
 SELECT b.memory_id AS id,s.scope,s.weight*
  CASE WHEN json_extract(a.node,'$.emotion')<>'' AND json_extract(a.node,'$.emotion')=json_extract(b.node,'$.emotion') THEN 0.98
       WHEN a.root_key=b.root_key THEN 0.95 ELSE 0.85 END AS weight
 FROM seeds s CROSS JOIN episode_nodes a ON a.memory_id=s.id
 CROSS JOIN episode_nodes b ON b.memory_id IN (
  SELECT memory_id FROM (SELECT memory_id FROM episode_nodes WHERE root_key=a.root_key AND parent_key=a.node_key ORDER BY memory_id DESC LIMIT 6)
  UNION SELECT memory_id FROM (SELECT memory_id FROM episode_nodes
   WHERE length(json_extract(a.node,'$.scene'))>=4 AND json_extract(node,'$.scene')=json_extract(a.node,'$.scene')
   AND memory_id<>s.id ORDER BY memory_id DESC LIMIT 4))
 JOIN memory_current c ON c.id=b.memory_id JOIN memories m ON m.id=b.memory_id AND m.scope=s.scope
 ORDER BY weight DESC,b.memory_id DESC LIMIT 6
), anchors AS (
 SELECT * FROM seeds UNION ALL SELECT * FROM nearby
), edges AS (
 SELECT id AS target,scope,weight FROM nearby
 UNION ALL
 SELECT b.memory_id,s.scope,s.weight
 FROM anchors s CROSS JOIN memory_sources a ON a.memory_id=s.id CROSS JOIN memory_sources b ON b.message_id=a.message_id
 WHERE a.memory_id<>b.memory_id
), related AS MATERIALIZED (
 SELECT m.id,max(e.weight) AS strength FROM edges e CROSS JOIN memories m ON m.id=e.target
 JOIN memory_current c ON c.id=m.id
 WHERE m.scope=e.scope AND (m.subject IN ('episode','quote') OR (m.kind='promise' AND m.status='active'))
 AND NOT EXISTS(SELECT 1 FROM direct d WHERE d.id=m.id)
 GROUP BY m.id ORDER BY m.subject='quote' DESC,strength DESC,m.id DESC LIMIT 3
)`
