package
{
    import flash.display.Sprite;
    import flash.external.ExternalInterface;
    import flash.text.TextField;

    [SWF(width="700", height="180", frameRate="30", backgroundColor="#ffffff")]
    public class QuizBridgeSmoke extends Sprite
    {
        private var _learning:QuizLearnState = new QuizLearnState();
        private var _text:TextField = new TextField();

        public function QuizBridgeSmoke()
        {
            _text.width = 680;
            _text.height = 170;
            _text.text = "SWF11 quiz bridge: ready (offline fixture)";
            addChild(_text);
            ExternalInterface.marshallExceptions = true;
            ExternalInterface.addCallback("mytCodecTests", codecTests);
            ExternalInterface.addCallback("mytJsonRoundTrip", roundTrip);
            ExternalInterface.addCallback("mytStartLearn", startLearn);
            ExternalInterface.addCallback("mytDailyAgentResult", acceptResult);
        }

        private function check(condition:Boolean, message:String):void
        {
            if (!condition) throw new Error(message);
        }

        public function codecTests():String
        {
            var nativeError:int = 0;
            // Deliberately reproduce the old failure, only in this regression fixture.
            try { JSON.stringify({ok:true}); }
            catch (nativeFailure:Error) { nativeError = nativeFailure.errorID; }
            var nativeParseError:int = 0;
            try { JSON.parse("{\"ok\":true}"); }
            catch (nativeParseFailure:Error) { nativeParseError = nativeParseFailure.errorID; }
            var controls:String = "";
            for (var i:int = 0; i < 32; i++) controls += String.fromCharCode(i);
            var sample:Object = {ok:true, count:1, text:controls + "中文\"\\\u2028\u2029\ud83d\ude00",
                nested:[null, false, -12.5e3, {value:0}], nonfinite:NaN};
            var decoded:Object = JsonCompat.parse(JsonCompat.stringify(sample));
            check(decoded.text === sample.text && decoded.nested[2] == -12500, "roundtrip failed");
            check(decoded.nonfinite === null, "nonfinite must encode as null");
            check(JsonCompat.parse(" \r\n\ttrue ") === true, "whitespace/literal failed");
            check(JsonCompat.parse("\"\\b\\f\\n\\r\\t\\/\\u4e2d\"") == "\b\f\n\r\t/中", "escapes failed");
            var invalid:Array = ["", "null trailing", "[1,]", "{\"a\":1,}", "01", "1.", "1e", "--2",
                "[true false]", "\"\\x41\"", "\"\\u00xz\"", "\"unterminated", "\"raw\nline\""];
            var deep:String = "0";
            for (i = 0; i < 70; i++) deep = "[" + deep + "]";
            invalid.push(deep);
            for each (var text:String in invalid)
            {
                var rejected:Boolean = false;
                try { JsonCompat.parse(text); } catch (invalidError:Error) { rejected = true; }
                check(rejected, "invalid JSON was accepted");
            }
            var cycle:Object = {};
            cycle.self = cycle;
            rejected = false;
            try { JsonCompat.stringify(cycle); } catch (cycleError:Error) { rejected = true; }
            check(rejected, "cycle was accepted");

            var state:QuizLearnState = new QuizLearnState();
            state.reset("last-question");
            var first:String = state.next(0);
            check(first == "last-question-1" && state.next(100) == "", "duplicate request");
            state.accept(first, {ok:false,error:"disk failure"}, 200);
            check(state.next(1199) == "", "missing backoff");
            var second:String = state.next(1200);
            check(!state.accept(first, {ok:true}, 1201) && !state.saved, "late result unlocked question");
            check(state.next(7700) == "", "timeout must enter backoff");
            var third:String = state.next(8700);
            check(third == "last-question-3", "timeout retry missing");
            state.accept(third, {ok:false,error:"disk failure"}, 8800);
            check(state.exhausted && state.next(20000) == "", "unbounded final-question retry");
            state.reset("next-question");
            first = state.next(0);
            state.accept(first, {ok:true,count:15}, 1);
            check(state.saved && !state.exhausted && state.next(10000) == "", "success not terminal");
            check(!state.accept(third, {ok:false}, 10001) && state.saved, "old question affected success");
            return JsonCompat.stringify({ok:true,nativeError:nativeError,nativeParseError:nativeParseError,
                invalidCases:invalid.length,
                controlRoundTrip:decoded.text === sample.text, stateTests:true});
        }

        public function roundTrip(text:String):String
        {
            return JsonCompat.pack(JsonCompat.unpack(text));
        }

        public function startLearn(text:String):Boolean
        {
            var payload:Object = JsonCompat.unpack(text);
            _learning.reset(String(payload.requestId));
            payload.requestId = _learning.next(0);
            _text.text = "SWF11 quiz bridge: learning server-answer fixture...";
            return ExternalInterface.call("mytDailyAgentRequest", JsonCompat.pack(payload)) === true;
        }

        public function acceptResult(kind:String, requestId:String, text:String):Boolean
        {
            var result:Object = JsonCompat.unpack(text);
            var accepted:Boolean = _learning.accept(requestId, result, 1);
            _text.text = _learning.saved ? "PASS: SWF11 -> IPC -> vector file -> SWF acknowledgement"
                : "FAIL: local learning was not confirmed";
            ExternalInterface.call("mytSmokeLearnResult", JsonCompat.stringify({accepted:accepted,
                saved:_learning.saved, requestId:requestId, result:result}));
            return accepted;
        }
    }
}
