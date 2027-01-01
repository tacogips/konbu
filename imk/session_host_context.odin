// Captures context around a composition and keeps a fallback from confirmed commits for clients
// that cannot provide document text.
package imk

import "base:runtime"
import "core:strings"
import "core:unicode/utf8"
import "konbu:engine"
import "konbu:model"

@(private = "package")
read_or_fallback_context :: proc(st: ^Session_Table, entry: ^Session_Entry, client: ^Client) -> Context_Result {
	ctx := read_context(client, st.allocator, st.context_range)
	if entry.closed {
		destroy_context_result(&ctx, st.allocator)
		return Context_Result{}
	}
	if ctx.supported {
		any_read_ok := ctx.left_read_ok || ctx.right_read_ok || len(ctx.left) > 0 || len(ctx.right) > 0
		use_fallback := false
		if !any_read_ok && len(entry.own_left) > 0 {
			must_have_text := ctx.left_end > 0
			if !must_have_text && client != nil && client.length != nil && !client_aborted(client) {
				doc_len, len_ok := client.length(client.data)
				if entry.closed {
					destroy_context_result(&ctx, st.allocator)
					return Context_Result{}
				}
				if len_ok && doc_len != NOT_FOUND && doc_len > 0 && ctx.right_start < doc_len {
					must_have_text = true
				}
			}
			use_fallback = must_have_text
		}
		if !use_fallback {
			// Real document context (including a truly empty client at the cursor) always wins;
			// discard any fallback committed buffer.
			if len(entry.own_left) > 0 {
				clear_entry_own_left(st, entry)
				sync_privacy_timer_after_clear(st)
			}
			return ctx
		}
		destroy_context_result(&ctx, st.allocator)
		ctx = Context_Result{}
	}
	if len(entry.own_left) > 0 {
		if !same_own_left_client(entry, client) {
			clear_entry_own_left(st, entry)
			sync_privacy_timer_after_clear(st)
			return ctx
		}
		max_chars := model.context_range_limit(st.context_range)
		if left_copy, ok := trim_left_context_tail(entry.own_left, max_chars, st.allocator); ok && len(left_copy) > 0 {
			return Context_Result{
				left          = left_copy,
				right         = "",
				supported     = true,
				from_own_left = true,
			}
		}
	}
	return ctx
}

@(private = "package")
set_entry_context :: proc(st: ^Session_Table, entry: ^Session_Entry, ctx: Context_Result, now: i64) {
	clear_entry_context(st, entry)
	entry.ctx_left = ctx.left
	entry.ctx_right = ctx.right
	entry.ctx_range = model.resolve_context_range(st.context_range)
	entry.has_context = ctx.supported
	if ctx.supported && !ctx.from_own_left {
		entry.comp_start_loc = ctx.left_end
		entry.has_comp_start_loc = true
		entry.comp_start_loc_queried = true
	} else {
		entry.comp_start_loc = 0
		entry.has_comp_start_loc = false
		entry.comp_start_loc_queried = false
	}
	if entry.has_sess {
		if ctx.supported {
			engine.session_set_left_brackets(&entry.sess, engine.bracket_stack_on_line(entry.ctx_left))
			engine.session_set_right_blocks_space(&entry.sess, engine.right_context_blocks_auto_space(entry.ctx_right))
		} else {
			engine.session_set_left_brackets(&entry.sess, engine.bracket_stack_on_line(entry.own_left) if len(entry.own_left) > 0 else {})
			engine.session_set_right_blocks_space(&entry.sess, false)
		}
	}
	if ctx.supported {
		entry.context_read_ns = now
		entry.ctx_privacy_gen = next_privacy_token(st)
		schedule_privacy_timer(st, entry.id, entry.ctx_privacy_gen)
	}
}

@(private = "package")
advance_entry_left_context :: proc(st: ^Session_Table, entry: ^Session_Entry, inserted: string, now: i64) {
	if entry == nil || len(inserted) == 0 {
		return
	}
	if entry.has_comp_start_loc {
		if u16_n, ok := utf16_len_of_utf8(inserted); ok {
			entry.comp_start_loc += u64(u16_n)
		}
	}
	if !entry.has_context {
		return
	}
	combined, cerr := strings.concatenate({entry.ctx_left, inserted}, st.allocator)
	if cerr != .None {
		return
	}
	// Keep at most `limit` trailing Unicode characters (LP10 & LP11), stopping at any newline.
	max_chars := model.context_range_limit(entry.ctx_range)
	start_off := 0
	for i := len(combined) - 1; i >= 0; i -= 1 {
		if combined[i] == '\n' || combined[i] == '\r' {
			start_off = i + 1
			break
		}
	}
	active := combined[start_off:]
	n_runes := utf8.rune_count_in_string(active)
	next_left := combined
	if start_off > 0 || n_runes > max_chars {
		off := start_off
		if n_runes > max_chars {
			skip := n_runes - max_chars
			for _ in 0 ..< skip {
				_, w := utf8.decode_rune_in_string(combined[off:])
				if w <= 0 {
					break
				}
				off += w
			}
		}
		trimmed, terr := strings.clone(combined[off:], st.allocator)
		delete(combined, st.allocator)
		if terr != .None {
			return
		}
		next_left = trimmed
	}
	if len(entry.ctx_left) > 0 {
		delete(entry.ctx_left, st.allocator)
	}
	entry.ctx_left = next_left
	if entry.has_sess {
		engine.session_set_left_brackets(&entry.sess, engine.bracket_stack_on_line(entry.ctx_left))
	}
	entry.context_read_ns = now
	entry.ctx_privacy_gen = next_privacy_token(st)
	schedule_privacy_timer(st, entry.id, entry.ctx_privacy_gen)
}

@(private = "package")
clear_entry_context :: proc(st: ^Session_Table, entry: ^Session_Entry) {
	if entry == nil {
		return
	}
	if len(entry.ctx_left) > 0 {
		delete(entry.ctx_left, st.allocator)
	}
	if len(entry.ctx_right) > 0 {
		delete(entry.ctx_right, st.allocator)
	}
	entry.ctx_left = ""
	entry.ctx_right = ""
	entry.has_context = false
	entry.comp_start_loc = 0
	entry.has_comp_start_loc = false
	entry.comp_start_loc_queried = false
	entry.context_read_ns = 0
	entry.ctx_privacy_gen = 0
	if entry.has_sess {
		engine.session_set_left_brackets(&entry.sess, engine.bracket_stack_on_line(entry.own_left) if len(entry.own_left) > 0 else {})
		engine.session_set_right_blocks_space(&entry.sess, false)
	}
}

@(private = "package")
clear_entry_own_left :: proc(st: ^Session_Table, entry: ^Session_Entry) {
	if entry == nil {
		return
	}
	if len(entry.own_left) > 0 {
		delete(entry.own_left, st.allocator)
	}
	entry.own_left = ""
	entry.own_left_ns = 0
	entry.own_left_privacy_gen = 0
	entry.own_left_client_data = nil
	entry.own_left_insert_fn = nil
	if entry.has_sess && !entry.has_context {
		engine.session_set_left_brackets(&entry.sess, {})
	}
}

@(private = "package")
append_entry_own_left :: proc(st: ^Session_Table, entry: ^Session_Entry, client: ^Client, inserted: string, now: i64) {
	if st == nil || entry == nil || !st.use_context || !entry.has_sess || entry.sess.comp.secure {
		return
	}
	if client == nil || client.insert_text == nil || len(inserted) == 0 {
		return
	}
	if len(entry.own_left) > 0 && !same_own_left_client(entry, client) {
		clear_entry_own_left(st, entry)
	}
	combined, cerr := strings.concatenate({entry.own_left, inserted}, st.allocator)
	if cerr != .None {
		return
	}
	defer delete(combined, st.allocator)
	max_chars := model.context_range_limit(st.context_range)
	next_left, ok := trim_left_context_tail(combined, max_chars, st.allocator)
	if !ok {
		return
	}
	if len(next_left) == 0 {
		clear_entry_own_left(st, entry)
		sync_privacy_timer_after_clear(st)
		return
	}
	if len(entry.own_left) > 0 {
		delete(entry.own_left, st.allocator)
	}
	entry.own_left = next_left
	entry.own_left_client_data = client.data
	entry.own_left_insert_fn = client.insert_text
	entry.own_left_ns = now
	entry.own_left_privacy_gen = next_privacy_token(st)
	if entry.has_sess && !entry.has_context {
		engine.session_set_left_brackets(&entry.sess, engine.bracket_stack_on_line(entry.own_left))
	}
	schedule_privacy_timer(st, entry.id, entry.own_left_privacy_gen)
}

@(private = "package")
trim_entry_own_left_to_range :: proc(st: ^Session_Table, entry: ^Session_Entry) {
	if st == nil || entry == nil || len(entry.own_left) == 0 {
		return
	}
	max_chars := model.context_range_limit(st.context_range)
	trimmed, ok := trim_left_context_tail(entry.own_left, max_chars, st.allocator)
	if !ok {
		return
	}
	if len(trimmed) == 0 {
		clear_entry_own_left(st, entry)
		return
	}
	delete(entry.own_left, st.allocator)
	entry.own_left = trimmed
	if entry.has_sess && !entry.has_context {
		engine.session_set_left_brackets(&entry.sess, engine.bracket_stack_on_line(entry.own_left))
	}
}

@(private = "package")
correct_own_left_after_undo :: proc(st: ^Session_Table, entry: ^Session_Entry, undone_surface: string) {
	if st == nil || entry == nil || len(entry.own_left) == 0 || len(undone_surface) == 0 {
		return
	}
	if strings.has_suffix(entry.own_left, undone_surface) {
		rem := entry.own_left[:len(entry.own_left) - len(undone_surface)]
		if len(rem) == 0 {
			clear_entry_own_left(st, entry)
		} else if cloned, err := strings.clone(rem, st.allocator); err == .None {
			delete(entry.own_left, st.allocator)
			entry.own_left = cloned
			if entry.has_sess && !entry.has_context {
				engine.session_set_left_brackets(&entry.sess, engine.bracket_stack_on_line(entry.own_left))
			}
		} else {
			clear_entry_own_left(st, entry)
		}
	} else {
		clear_entry_own_left(st, entry)
	}
	sync_privacy_timer_after_clear(st)
}

@(private = "package")
same_own_left_client :: proc(entry: ^Session_Entry, client: ^Client) -> bool {
	if entry == nil || client == nil || client.insert_text == nil {
		return false
	}
	return entry.own_left_client_data == client.data &&
		entry.own_left_insert_fn == client.insert_text
}

@(private = "package")
trim_left_context_tail :: proc(src: string, max_chars: int, allocator: runtime.Allocator) -> (string, bool) {
	if len(src) == 0 || max_chars <= 0 {
		return "", true
	}
	start_off := 0
	pos := len(src)
	for pos > 0 {
		r, w := utf8.decode_last_rune_in_string(src[:pos])
		if w <= 0 {
			break
		}
		if model.is_context_line_break(r) {
			start_off = pos
			break
		}
		pos -= w
	}
	active := src[start_off:]
	if len(active) == 0 {
		return "", true
	}
	n_runes := utf8.rune_count_in_string(active)
	off := start_off
	if n_runes > max_chars {
		skip := n_runes - max_chars
		for _ in 0 ..< skip {
			_, w := utf8.decode_rune_in_string(src[off:])
			if w <= 0 {
				break
			}
			off += w
		}
	}
	cloned, err := strings.clone(src[off:], allocator)
	if err != .None {
		return "", false
	}
	return cloned, true
}
