#+build darwin
package imk

import "core:c"

@(private = "file", default_calling_convention = "c")
foreign {
	konbu_english_word :: proc(word: [^]u8, n: c.size_t) -> bool ---
}

// Require dictionary evidence and spelling unusual in Japanese. Short,
// vowel-ended romaji ("kana", "sake", "kikai") should remain Japanese.
@(private = "package")
likely_english :: proc(word: string) -> bool {
	lower: [48]u8
	if len(word) < 3 || len(word) > len(lower) do return false
	unusual := false
	for i in 0 ..< len(word) {
		c := word[i]
		if c >= 'A' && c <= 'Z' do c += 'a' - 'A'
		if c < 'a' || c > 'z' do return false
		lower[i] = c
		if c == 'l' || c == 'v' || c == 'x' || c == 'q' {
			unusual = true
		}
	}
	w := string(lower[:len(word)])
	// Common modern terms missing from older system dictionaries, and
	// high-frequency exceptions with ambiguous final vowels.
	switch w {
	case "the", "and", "you", "for", "how", "new", "yes", "why", "can", "now",
	     "this", "that", "they", "your", "what", "when", "with", "from", "have", "want",
	     "time", "like", "love", "work", "make", "book", "name", "text", "word", "help",
	     "house", "music", "orange", "image", "phone", "mouse", "example", "language",
	     "app", "api", "css", "cpu", "gpu", "git", "html", "http", "https", "json",
	     "url", "usb", "pdf", "sdk", "sql", "ssh", "mac", "ios", "wifi", "code", "data",
	     "github", "google", "apple", "swift", "python", "javascript", "typescript", "linux",
	     "macos", "iphone", "ipad", "openai", "chatgpt", "docker", "internet", "email",
	     "online", "website", "browser", "software", "programming", "computer", "keyboard",
	     "hello", "world", "test", "english", "thanks", "thank", "thankyou", "please",
	     "good", "morning", "today", "tomorrow", "message", "coffee", "office", "video",
	     "welcome", "update", "support", "file", "save", "copy", "paste", "open", "close",
	     "build", "debug", "error", "search", "server", "client", "settings", "password":
		return true
	}
	if len(w) < 5 do return false
	switch w[len(w)-1] {
	case 'a', 'e', 'i', 'o', 'u', 'n':
		if !unusual do return false
	}
	if konbu_english_word(raw_data(w), c.size_t(len(w))) do return true
	// The system word list usually contains headwords rather than plurals.
	return len(w) > 5 && w[len(w)-1] == 's' && konbu_english_word(raw_data(w), c.size_t(len(w)-1))
}
