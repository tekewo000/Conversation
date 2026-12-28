package main

import "core:testing"

@(test)
update_restarter_protects_work_and_external_data :: proc(t: ^testing.T) {
    h: Host
    h.backup_results = make(map[string]Backup_Response)
    defer delete(h.backup_results)
    testing.expect(t, can_restart(&h))
    for flag in ([]^bool{&h.replying,&h.extracting,&h.indexing,&h.stopping}) {
        flag^ = true
        testing.expect(t, !can_restart(&h))
        flag^ = false
    }
    h.lookups = 1
    testing.expect(t, !can_restart(&h))
    h.lookups = 0
    h.clients = 1
    testing.expect(t, !can_restart(&h))
    h.clients = 0
    h.backup_results["person"] = {running=true}
    testing.expect(t, !can_restart(&h))
    h.backup_results["person"] = {}
    testing.expect(t, can_restart(&h))
    root :: "C:\\Apps\\ConversationDesktop"
    testing.expect(t, inside_installation(root, root))
    testing.expect(t, inside_installation("c:\\apps\\CONVERSATIONDESKTOP\\current\\data", root))
    testing.expect(t, !inside_installation("C:\\Apps\\Conversation\\Daemon", root))
    testing.expect(t, !inside_installation("C:\\Apps\\ConversationDesktop-data", root))
}
