app [main!] {
	pf: platform "https://github.com/roc-lang/basic-cli/releases/download/0.28.1/7brgwR8YUqfeGrkdfF1V4GPPN7DnP7ftqub9KcrTEZtr.tar.zst",
	rook: "../../rook/main.roc",
	sdkgen: "../../sdkgen/main.roc",
}

import pf.Cmd
import pf.OsStr
import pf.Path
import pf.Stderr
import pf.Stdout
import rook.Codec
import rook.JsonValue
import sdkgen.Sdkgen

## Generates the Stripe package's resource modules from Stripe's OpenAPI
## spec. Run it from the repository's root:
##
##     zig build stripe/generate      # write libraries/stripe/*.roc
##     zig build stripe/check         # fail if they are not current
##
## The spec is pinned by commit and SHA-256. It is downloaded with curl
## (which honours HTTPS_PROXY) into .cache/stripe/ the first time, and a
## file whose hash differs is refused.

## Stripe's spec at a pinned commit of github.com/stripe/openapi.
spec : { url : Str, sha256 : Str }
spec = {
	url: "https://raw.githubusercontent.com/stripe/openapi/9bc1e212b9e30211cfa7a29867417e1ee427d6bc/openapi/spec3.sdk.json",
	sha256: "6e8a90393871c201c345668eea60d79506c426463b09d220a006ccad5e09d688",
}

## The package's resources. To add one, name its schema and the methods
## it offers, then run `zig build stripe/generate`.
config : Sdkgen.Config
config = {
	source: "Stripe's OpenAPI spec",
	config_path: "libraries/stripe/generate/main.roc",
	command: "zig build stripe/generate",
	resources: [customers, checkout_sessions, charges, disputes],
}

customers : Sdkgen.Resource
customers = {
	name: "Customers",
	schema: "customer",
	models: ["address", "shipping"],
	methods: [
		{ name: "create", operation: "create", nested: All },
		{ name: "get", operation: "retrieve", nested: All },
		{ name: "update", operation: "update", nested: All },
		{ name: "delete", operation: "delete", nested: All },
		{ name: "list", operation: "list", nested: All },
	],
}

checkout_sessions : Sdkgen.Resource
checkout_sessions = {
	name: "CheckoutSessions",
	schema: "checkout.session",
	models: [],
	methods: [
		{ name: "create", operation: "create", nested: Only(["line_items", "line_items.price_data", "line_items.price_data.product_data", "line_items.adjustable_quantity", "subscription_data"]) },
		{ name: "get", operation: "retrieve", nested: All },
		{ name: "list", operation: "list", nested: All },
		{ name: "expire", operation: "expire", nested: All },
	],
}

charges : Sdkgen.Resource
charges = {
	name: "Charges",
	schema: "charge",
	models: [],
	methods: [
		{ name: "get", operation: "retrieve", nested: All },
		{ name: "list", operation: "list", nested: All },
	],
}

disputes : Sdkgen.Resource
disputes = {
	name: "Disputes",
	schema: "dispute",
	models: [],
	methods: [
		{ name: "get", operation: "retrieve", nested: All },
		{ name: "list", operation: "list", nested: All },
	],
}

package_dir : Str
package_dir = "libraries/stripe"

main! = |args| {
	mode = match args.map(|arg| OsStr.to_str_try(arg) ?? "") {
		["write"] => Write
		["check"] => Check
		_ => return fail!("usage: generate write|check")
	}
	text = spec_text!() ? |problem| fail_value!(problem)
	doc = JsonValue.parse(text) ? |InvalidJson(problem)| fail_value!("the spec is not JSON: ${problem}")
	files = match Sdkgen.generate(doc, config) {
		Ok(made) => made
		Err(InvalidSpec(problem)) => return fail!("the spec does not have what the config asks for: ${problem}")
		Err(InvalidConfig(problem)) => return fail!("the config cannot be generated: ${problem}")
	}
	match mode {
		Write => {
			for file in files {
				Path.write_utf8!(Path.utf8("${package_dir}/${file.path}"), file.text) ? |_| Exit(1)
			}
			Stdout.line!("Wrote ${files.len().to_str()} files in ${package_dir}.") ? |_| Exit(1)
			Ok({})
		}
		Check => {
			var $stale = []
			for file in files {
				current = Path.read_utf8!(Path.utf8("${package_dir}/${file.path}")) ?? ""
				if current != file.text {
					$stale = $stale.append(file.path)
				}
			}
			if $stale.is_empty() {
				Stdout.line!("The generated files in ${package_dir} are current.") ? |_| Exit(1)
				Ok({})
			} else {
				fail!("These files differ from what the spec and config make: ${Str.join_with($stale, ", ")}. Run `zig build stripe/generate`.")
			}
		}
	}
}

## The spec's text: the cached copy if its hash matches, or a fresh
## download that must match.
spec_text! : () => Try(Str, Str)
spec_text! = || {
	cache = "${cache_dir}/spec-${spec.sha256}.json"
	match Path.read_bytes!(Path.utf8(cache)) {
		Ok(bytes) if Codec.sha256_hex(bytes) == spec.sha256 => return Ok(Str.from_utf8_lossy(bytes))
		_ => {}
	}
	Path.create_all!(Path.utf8(cache_dir)) ? |_| "cannot make ${cache_dir}"
	partial = "${cache}.part"
	_ = Cmd.call!(OsStr.from_str("curl"), ["-sSfL", "--retry", "3", "-o", partial, spec.url].map(OsStr.from_str)) ? |_| "curl could not download ${spec.url}"
	bytes = Path.read_bytes!(Path.utf8(partial)) ? |_| "cannot read ${partial}"
	if Codec.sha256_hex(bytes) != spec.sha256 {
		return Err("the spec at ${spec.url} has SHA-256 ${Codec.sha256_hex(bytes)}, not ${spec.sha256}")
	}
	Path.rename!(Path.utf8(partial), Path.utf8(cache)) ? |_| "cannot move ${partial}"
	Ok(Str.from_utf8_lossy(bytes))
}

cache_dir : Str
cache_dir = ".cache/stripe"

fail! : Str => Try({}, [Exit(I32)])
fail! = |message| {
	_ = Stderr.line!(message)
	Err(Exit(1))
}

fail_value! : Str => [Exit(I32)]
fail_value! = |message| {
	_ = Stderr.line!(message)
	Exit(1)
}
