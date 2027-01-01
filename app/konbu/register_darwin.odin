#+build darwin
package konbu_app

import "core:fmt"
import "konbu:setup"

// `konbu --register`. Run after an installation; it neither enables nor selects an input source.
register_input_source :: proc() -> bool {
	status, has_bundle := setup.register_own_bundle()
	if !has_bundle {
		fmt.eprintln("konbu --register: not inside an app bundle")
		return false
	}
	if status != 0 {
		fmt.eprintfln("konbu --register: macOS refused the input method (%d)", status)
		return false
	}
	fmt.println("konbu: registered; add it under System Settings > Keyboard > Text Input")
	return true
}
