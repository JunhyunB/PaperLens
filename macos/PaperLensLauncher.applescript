set launcherScript to "/Users/gimsangjin/workspace/PaperLens/scripts/launch_paperlens.sh"

try
	set appUrl to do shell script quoted form of launcherScript
	open location appUrl
on error errMsg number errNum
	display dialog "PaperLens 실행 실패" & return & return & errMsg buttons {"OK"} default button "OK" with icon stop
end try
