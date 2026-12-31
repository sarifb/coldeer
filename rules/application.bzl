"""Declare a desktop package and route platform builds to a cross target."""
load("@prelude//:rules.bzl", "alias", "configured_alias", "cxx_binary")
load(":defs.bzl", "coldeer_package")

def _run(ctx):
    tree = ctx.attrs.package[DefaultInfo].default_outputs[0]
    return [DefaultInfo(default_output = tree), RunInfo(args = cmd_args(tree, format = "{}/bin/" + ctx.attrs.program))]

_run_package = rule(impl = _run, attrs = {"package": attrs.dep(), "program": attrs.string()})

def application(name, srcs, deps, assets, compiler_flags, linker_flags, platforms, cross, **kwargs):
    """Map each suffix to (constraint label, platform label).

    The cross macro owns target-specific linking and packaging. It receives
    name, srcs, deps, assets and any remaining keyword arguments.
    """
    cxx_binary(
        name = name + "-bin",
        executable_name = name,
        srcs = srcs,
        compiler_flags = compiler_flags,
        linker_flags = linker_flags,
        deps = deps,
    )
    coldeer_package(
        name = name + "-pkg",
        binaries = [":" + name + "-bin"],
        extra_files = {"bin/" + asset.split("/")[-1]: asset for asset in assets},
    )
    _run_package(name = name + "-desktop", package = ":" + name + "-pkg", program = name)
    cross(name = name + "-cross", srcs = srcs, deps = deps, assets = assets, **kwargs)
    choices = {"DEFAULT": ":" + name + "-desktop"}
    for suffix, (constraint, platform) in platforms.items():
        choices[constraint] = ":" + name + "-cross"
        configured_alias(
            name = name + "-" + suffix,
            actual = ":" + name,
            configured_actual = (":" + name, platform),
        )
    alias(name = name, actual = select(choices))

Sdk = provider(fields = ["platform", "env", "flags"])

def _sdk(ctx):
    if ctx.attrs.error:
        fail(ctx.attrs.error)
    if not ctx.attrs.env:
        fail("No Nix SDK configured for " + ctx.attrs.platform)
    for tool in ["CC", "CXX", "AR", "PATH"]:
        if not ctx.attrs.env.get(tool):
            fail("Missing " + tool + " in " + ctx.attrs.platform + " toolchain")
    return [DefaultInfo(), Sdk(platform = ctx.attrs.platform, env = ctx.attrs.env, flags = ctx.attrs.flags)]

sdk_toolchain = rule(impl = _sdk, is_toolchain_rule = True, attrs = {
    "platform": attrs.string(),
    "error": attrs.string(default = ""),
    "env": attrs.dict(attrs.string(), attrs.string()),
    "flags": attrs.list(attrs.string(), default = []),
})

_MODES = {
    "release": ["-O2"],
    "debug": ["-O0", "-g"],
    "size": ["-Oz", "-DNDEBUG"],
    "sanitize": ["-O1", "-g", "-fsanitize=address,undefined", "-fno-omit-frame-pointer"],
}

def mode_flags(mode):
    if mode not in _MODES:
        fail("Unknown build mode: " + mode + ". Choose " + ", ".join(_MODES.keys()))
    return _MODES[mode]

def compile_archive(ctx, sdk, sources, flags):
    """Compile one C or Objective-C archive per rule, with an action per source."""
    if not sources:
        fail("An archive requires at least one source")
    objects = []
    for i, source in enumerate(sources):
        obj = ctx.actions.declare_output(str(i) + ".o")
        args = cmd_args(sdk.env["CC"], sdk.flags, flags, "-c", source, "-o", obj.as_output())
        ctx.actions.run(args, category = "compile", identifier = str(i), env = sdk.env)
        objects.append(obj)
    lib = ctx.actions.declare_output("lib" + ctx.label.name + ".a")
    ctx.actions.run(cmd_args(sdk.env["AR"], "rcs", lib.as_output(), objects), env = sdk.env, category = "archive")
    return lib
