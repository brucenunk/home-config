"\n".join([
    record
    for key, info in (providers(target) or {}).items()
    # Bazel can expose JavaInfo under a provider-qualified name.
    if key == "JavaInfo" or key.endswith("%JavaInfo")
    for record in (
        # Only the owning target contributes the ordered compile classpath.
        ["owner"] + ["compile\t" + f.path for f in info.compilation_info.compilation_classpath.to_list()]
        if str(target.label) in [__OWNER__, __CANONICAL_OWNER__] and info.compilation_info != None else []
    ) + [
        "jar\t" + output.compile_jar.path + "\t" + output.class_jar.path + "\t" +
        (source.path if source else "") + "\t" +
        # Request the external source file itself, not its producing rule's default outputs.
        (str(owner).split(":", 1)[0] + ":" + path[len(package):]
         if owner and path.startswith(package) else "")
        for output in info.java_outputs
        if output.compile_jar != None and output.class_jar != None
        # Different Java rules expose source_jars as either a list or a depset.
        for sources in [output.source_jars.to_list() if type(output.source_jars) == "depset" else output.source_jars]
        for source in [sources[0] if sources else None]
        for owner in [source.owner if __FETCH_SOURCES__ and source and source.short_path.startswith("../") else None]
        for path in [source.short_path.split("/", 2)[-1] if owner else ""]
        for package in [(owner.package + "/") if owner and owner.package else ""]
    ]
])