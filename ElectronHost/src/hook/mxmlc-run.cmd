@echo off
cd /d V:\labubu\game\sjsj-xiaoxion-client\ElectronHost\src\hook
set FLEXSDK=E:\path\flex416
set PLAYERGLOBAL=E:\path\playerglobal32_0.swc
set JAVA=E:\path\jre8\bin\java.exe
"%JAVA%" -Duser.language=en -Duser.country=US "-Dflexlib=%FLEXSDK%\frameworks" -jar "%FLEXSDK%\lib\mxmlc.jar" ^
    -load-config= "-source-path+=V:\labubu\game\sjsj-xiaoxion-client\ElectronHost\src\hook" ^
    "-source-path+=V:\labubu\game\sjsj-xiaoxion-client\ElectronHost\src\util" ^
    "-output=V:\labubu\game\sjsj-xiaoxion-client\ElectronHost\src\hook\dist\hook.swf" ^
    -swf-version=11 "-external-library-path+=%PLAYERGLOBAL%" ^
    -debug=false -optimize=true -locale=en_US -includes+=mythkF5 -includes+=mythkF9 -includes+=JChainFilter -includes+=AttackRate -includes+=ShuangXiangAuto -includes+=SoulUpgradeAuto ^
    "V:\labubu\game\sjsj-xiaoxion-client\ElectronHost\src\hook\Hook.as" > "V:\labubu\game\sjsj-xiaoxion-client\ElectronHost\src\hook\mxmlc-out.txt" 2>&1
echo exit=%errorlevel%
