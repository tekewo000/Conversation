package conversation

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"
import "core:time"

@(test)
repeated_fts_grams_recall_the_same_sources :: proc(t: ^testing.T) {
	dir, create_error := os.make_directory_temp("", "conversation-fts-repeat-*", context.allocator)
	assert(create_error == nil)
	defer delete(dir)
	defer os.remove_all(dir)
	path := strings.clone_to_cstring(dir)
	defer delete(path)
	defer conversation_close()
	assert(conversation_init(path))

	assert(conversation_add_message("user", "夏祭りの花火が見たい。") == 1)
	assert(conversation_add_message("assistant", "来年も一緒に夏祭りへ行こう。") == 2)
	assert(conversation_apply_job(1, `{"memories":[{"kind":"promise","actor":"assistant","subject":"friend","key":"夏祭り","text":"来年も一緒に夏祭りへ行こう","scope":"shared","certainty":"explicit","status":"active","source_ids":[2]}]}`))
	repeated := strings.repeat("雑談。", #config(FTS_REPEAT_HISTORY_REPEATS, 64))
	defer delete(repeated)
	padded := strings.clone_to_cstring(repeated)
	defer delete(padded)
	for _ in 0..<4 {
		assert(conversation_add_message("user", padded) > 0)
		assert(conversation_add_message("assistant", padded) > 0)
	}
	prefix := strings.repeat("雑談。", #config(FTS_REPEAT_QUERY_REPEATS, 6))
	defer delete(prefix)
	lookup := strings.concatenate({prefix, "夏祭り"})
	defer delete(lookup)
	query := strings.clone_to_cstring(lookup)
	defer delete(query)

	recalled := conversation_context_semantic(query, "[]")
	assert(recalled != nil, string(conversation_error()))
	testing.expect(t, strings.contains(string(recalled), `"source_ids":[2]`))
	testing.expect(t, strings.contains(string(recalled), "来年も一緒に夏祭りへ行こう"))

	if #config(FTS_REPEAT_REPORT, false) {
		samples: [7]f64
		for &elapsed in samples {
			start := time.tick_now()
			assert(conversation_context_semantic(query, "[]") != nil)
			elapsed = time.duration_milliseconds(time.tick_since(start))
		}
		slice.sort(samples[:])
		fmt.eprintf("Repeated FTS lookup, %d samples (ms): %v. Median %.3f ms.\n", len(samples), samples, samples[3])
	}
}

@(test)
fts_match_has_one_clause_per_distinct_trigram :: proc(t: ^testing.T) {
	text, match, ok := search_arguments("雑談。雑談。")
	assert(ok)
	defer delete(match)
	testing.expect_value(t, text, "雑談。雑談。")
	testing.expect_value(t, string(match), `"雑談。" OR "談。雑" OR "。雑談"`)
}
