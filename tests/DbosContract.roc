import pf.Env
import Check
import Server
import Tool

DbosContract :: [].{
	run! : Str => Try({}, Str)
	run! = |helper| {
		cwd = Env.cwd!() ? |_| "No working directory"
		root = cwd.display()
		manifest = "examples/dbos-sdk/workflows.toml"
		Tool.call!(helper, ["rook", "dbos-codegen", manifest, "--check"])?
		Check.say!("ok - the example's bindings are current")?
		web = "${root}/platforms/web"
		Tool.scratch!(
			|dir| {
				fixture = "${dir}/workflows.toml"
				Tool.write!(fixture, Str.concat(Tool.read!(manifest)?, index_page))?
				Tool.call!(helper, ["rook", "dbos-codegen", fixture])?
				Tool.call!(helper, ["rook", "dbos-codegen", fixture, "--check"])?
				Check.say!("ok - a record input generates bindings that check as current")?
				compiles!("the worker registry", "${dir}/worker", "${web}/dbos/linear", ["${root}/scripts/roc", "check"], registry)?
				compiles!("the client", dir, "${web}/upstream/platform", [helper, "roc", "check"], client)?
				sdk!("${dir}/jobs.rs", "${web}/upstream")?
				Check.say!("Verified generated scalar and record bindings and rejected incompatible Roc and Rust handlers.")
			},
		)
	}
}

index_page =
	\\
	\\[workflow.index_page]
	\\name = "example.index"
	\\queue = "index"
	\\input = { slug = "Str", page = "U64" }
	\\

Code : { source : Str, broken : Str }

client : Code
client = {
	source: \\import Jobs
		\\Probe :: [].{
		\\    run! = || {
		\\        _ = Jobs.echo!("scalar", 7.U64)?
		\\        Jobs.index_page!("record", { slug: "post", page: 2.U64 })
		\\    }
		\\}
		\\
	,
	broken: \\import Jobs
		\\Probe :: [].{
		\\    run! = || {
		\\        _ = Jobs.echo!("scalar", 7.U64)?
		\\        Jobs.index_page!("record", { slug: 3.U64, page: 2.U64 })
		\\    }
		\\}
		\\
}

registry : Code
registry = {
	source: \\import Registered
		\\Probe :: [].{
		\\    workflows = || Registered.workflows({ echo!: echo!, index_page!: index_page! })
		\\    echo! : U64 => Try(U64, [Suspend, Failed])
		\\    echo! = |value| Ok(value)
		\\    index_page! : Registered.IndexPageInput => Try(Str, [Suspend, Failed])
		\\    index_page! = |input| Ok(input.slug)
		\\}
		\\
	,
	broken: \\import Registered
		\\Probe :: [].{
		\\    workflows = || Registered.workflows({ echo!: echo!, index_page!: index_page! })
		\\    echo! : Str => Try(U64, [Suspend, Failed])
		\\    echo! = |value| Ok(value.count_utf8_bytes())
		\\    index_page! : Registered.IndexPageInput => Try(Str, [Suspend, Failed])
		\\    index_page! = |input| Ok(input.slug)
		\\}
		\\
}

compiles! = |what, dir, host, checker, code| {
	Tool.write!("${dir}/main.roc", "package [Probe] { pf: platform \"${relative(dir, "${host}/main.roc")}\" }\n")?
	check! = |source| {
		Tool.write!("${dir}/Probe.roc", source)?
		program = checker.first() ?? "roc"
		ran = Server.command!(program, checker.drop_first(1).concat(["${dir}/main.roc", "--no-cache"]), []).stdout(Capture).stderr(MergeWithStdout).run!() ? |err| "${program}: ${Str.inspect(err)}"
		Ok((ran.status == Exited(0), Str.from_utf8_lossy(ran.stdout_bytes)))
	}
	(ok, printed) = check!(code.source)?
	Check.that!("${what} compiles against the bindings", ok, printed)?
	(refused, report) = check!(code.broken)?
	Check.that!("${what} rejects a handler of the wrong type", !refused and report.contains("type mismatch"), report)
}

sdk! = |generated, upstream| {
	name = "rook_contract_${Tool.random_hex!(1)?}"
	example = "${upstream}/examples/${name}"
	Tool.mkdir!(example)?
	result = rust!(generated, upstream, example, name)
	_ = Tool.remove_all!(example)
	result
}

rust! = |generated, upstream, example, name| {
	Tool.write!("${example}/jobs.rs", Tool.read!(generated)?)?
	source =
		\\mod jobs;
		\\async fn run_workflow<I: serde::Serialize, O: serde::de::DeserializeOwned>(
		\\    _: unsafe extern "C" fn() -> u8, _: &'static str, _: I,
		\\) -> dbos::Result<O> { unreachable!() }
		\\fn main() {}
		\\
	check! = |main| {
		Tool.write!("${example}/main.rs", main)?
		ran = Server.command!("cargo", ["check", "--locked", "--example", name], []).cwd(Tool.path(upstream)).stdout(Capture).stderr(MergeWithStdout).run!() ? |err| "cargo: ${Str.inspect(err)}"
		Ok((ran.status == Exited(0), Str.from_utf8_lossy(ran.stdout_bytes)))
	}
	(ok, printed) = check!(source)?
	Check.that!("the SDK host compiles the registrations", ok, printed)?
	(refused, report) = check!(source.replace_each("_: I,", "_: String,"))?
	Check.that!("and rejects a runner of the wrong input type", !refused and report.contains("mismatched types"), report)
}

relative : Str, Str -> Str
relative = |from, target| {
	clean = |path| path.split_on("/").keep_if(|part| !part.is_empty() and part != ".").fold([], |parts, part| if (part == ".." and !parts.is_empty() and parts.last() != Ok("..")) parts.drop_last(1) else parts.append(part))
	a = clean(from)
	b = clean(target)
	(shared, _) = List.map2(a, b, |x, y| x == y).fold((0, Bool.True), |(n, before), same| if (before and same) (n + 1, Bool.True) else (n, Bool.False))
	Str.join_with(List.repeat("..", a.len() - shared).concat(b.drop_first(shared)), "/")
}

expect relative("/tmp/x", "/home/user/rook/platforms/web/main.roc") == "../../home/user/rook/platforms/web/main.roc"
expect relative("/home/user/rook/platforms/web", "/home/user/rook/platforms/web/dbos/linear/main.roc") == "dbos/linear/main.roc"
expect relative("/a/b", "/a/c/d") == "../c/d"
