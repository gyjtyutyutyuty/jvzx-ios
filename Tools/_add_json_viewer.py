import io

p = r"JVZX.xcodeproj\project.pbxproj"
s = io.open(p, encoding="utf-8").read()

build_id = "8D2B3C4D5E6F708192A3B4C5"
file_id = "7C1A2B3C4D5E6F708192A3B4"

assert "JSONViewer.swift" not in s, "already added"

s = s.replace(
    "\t\tD4F1AEA2EB7F05A0456AE80E /* UnityBundle.swift in Sources */ = {isa = PBXBuildFile; fileRef = 662A1DF12D29196C14A507B2 /* UnityBundle.swift */; };\n",
    "\t\tD4F1AEA2EB7F05A0456AE80E /* UnityBundle.swift in Sources */ = {isa = PBXBuildFile; fileRef = 662A1DF12D29196C14A507B2 /* UnityBundle.swift */; };\n"
    "\t\t%s /* JSONViewer.swift in Sources */ = {isa = PBXBuildFile; fileRef = %s /* JSONViewer.swift */; };\n" % (build_id, file_id))

s = s.replace(
    "\t\t662A1DF12D29196C14A507B2 /* UnityBundle.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = UnityBundle.swift; sourceTree = \"<group>\"; };\n",
    "\t\t662A1DF12D29196C14A507B2 /* UnityBundle.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = UnityBundle.swift; sourceTree = \"<group>\"; };\n"
    "\t\t%s /* JSONViewer.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = JSONViewer.swift; sourceTree = \"<group>\"; };\n" % file_id)

s = s.replace(
    "\t\t\t\t3E02A8448B21EA58E843F9D9 /* Theme.swift */,\n\t\t\t);\n\t\t\tpath = UI;",
    "\t\t\t\t3E02A8448B21EA58E843F9D9 /* Theme.swift */,\n\t\t\t\t%s /* JSONViewer.swift */,\n\t\t\t);\n\t\t\tpath = UI;" % file_id)

s = s.replace(
    "\t\t\t\tD4F1AEA2EB7F05A0456AE80E /* UnityBundle.swift in Sources */,\n\t\t\t);",
    "\t\t\t\tD4F1AEA2EB7F05A0456AE80E /* UnityBundle.swift in Sources */,\n\t\t\t\t%s /* JSONViewer.swift in Sources */,\n\t\t\t);" % build_id)

io.open(p, "w", encoding="utf-8", newline="\n").write(s)
print("patched")
