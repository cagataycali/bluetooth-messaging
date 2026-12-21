# Called from C by name.
-keep class technology.tiny.bluetoothmessaging.Core { native <methods>; }
-keep interface technology.tiny.bluetoothmessaging.Core$Callbacks { *; }
-keep class * implements technology.tiny.bluetoothmessaging.Core$Callbacks { *** onEvent(...); *** read(...); }
