package
{
    // SWF11 cannot resolve the native JSON class even on newer Flash players.
    // Keep both directions of the ExternalInterface protocol independent of it.
    public class JsonCompat
    {
        private static const MAX_DEPTH:int = 64;
        private static const WIRE_PREFIX:String = "myt-json-v1:";

        // Pepper's ExternalInterface can interpret backslashes/control characters twice.
        public static function pack(value:*):String
        {
            return WIRE_PREFIX + encodeURIComponent(stringify(value));
        }

        public static function unpack(text:String):*
        {
            return parse(text.indexOf(WIRE_PREFIX) == 0
                ? decodeURIComponent(text.substr(WIRE_PREFIX.length)) : text);
        }

        public static function parse(text:String):*
        {
            return new JsonCompatReader(text).read();
        }

        public static function stringify(value:*):String
        {
            return encode(value, [], 0);
        }

        private static function encode(value:*, parents:Array, depth:int):String
        {
            if (depth > MAX_DEPTH) throw new Error("JSON nesting limit exceeded");
            if (value === null || value === undefined) return "null";
            if (value is String) return quote(String(value));
            if (value is Boolean) return value ? "true" : "false";
            if (value is Number || value is int || value is uint)
                return isFinite(Number(value)) ? String(value) : "null";
            if (parents.indexOf(value) >= 0) throw new Error("Circular JSON value");
            parents.push(value);
            var parts:Array = [];
            if (value is Array)
            {
                for (var i:int = 0; i < value.length; i++)
                    parts.push(encode(value[i], parents, depth + 1));
            }
            else
            {
                for (var key:String in value)
                    parts.push(quote(key) + ":" + encode(value[key], parents, depth + 1));
            }
            parents.pop();
            return value is Array ? "[" + parts.join(",") + "]" : "{" + parts.join(",") + "}";
        }

        private static function quote(text:String):String
        {
            var out:Array = ["\""];
            for (var i:int = 0; i < text.length; i++)
            {
                var code:int = text.charCodeAt(i);
                var ch:String = text.charAt(i);
                if (ch == "\"" || ch == "\\") out.push("\\" + ch);
                else if (code < 32 || code == 0x2028 || code == 0x2029
                    || (code >= 0xd800 && code <= 0xdfff))
                    out.push("\\u" + ("0000" + code.toString(16)).substr(-4));
                else out.push(ch);
            }
            out.push("\"");
            return out.join("");
        }
    }
}

    internal class JsonCompatReader
    {
        private var _text:String;
        private var _pos:int = 0;

        public function JsonCompatReader(text:String)
        {
            if (text == null || text.length > 1024 * 1024) throw new Error("Invalid JSON size");
            _text = text;
        }

        public function read():*
        {
            var result:* = value(0);
            whitespace();
            if (_pos != _text.length) fail();
            return result;
        }

        private function fail():void
        {
            // Position only: never echo model content, game text or credentials.
            throw new Error("Invalid JSON at position " + _pos);
        }

        private function whitespace():void
        {
            while (_pos < _text.length)
            {
                var c:int = _text.charCodeAt(_pos);
                if (c != 32 && c != 9 && c != 10 && c != 13) break;
                _pos++;
            }
        }

        private function value(depth:int):*
        {
            if (depth > 64) throw new Error("JSON nesting limit exceeded");
            whitespace();
            var ch:String = _text.charAt(_pos);
            if (ch == "\"") return stringValue();
            if (ch == "{") return objectValue(depth + 1);
            if (ch == "[") return arrayValue(depth + 1);
            if (_text.substr(_pos, 4) == "true") { _pos += 4; return true; }
            if (_text.substr(_pos, 5) == "false") { _pos += 5; return false; }
            if (_text.substr(_pos, 4) == "null") { _pos += 4; return null; }
            var match:Array = /^-?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?/.exec(_text.substr(_pos));
            if (!match) { fail(); return null; }
            _pos += String(match[0]).length;
            return Number(match[0]);
        }

        private function stringValue():String
        {
            _pos++;
            var out:Array = [];
            while (_pos < _text.length)
            {
                var ch:String = _text.charAt(_pos++);
                if (ch == "\"") return out.join("");
                if (ch.charCodeAt(0) < 32) fail();
                if (ch != "\\") { out.push(ch); continue; }
                ch = _text.charAt(_pos++);
                if (ch == "\"" || ch == "\\" || ch == "/") out.push(ch);
                else if (ch == "b") out.push("\b");
                else if (ch == "f") out.push("\f");
                else if (ch == "n") out.push("\n");
                else if (ch == "r") out.push("\r");
                else if (ch == "t") out.push("\t");
                else if (ch == "u")
                {
                    var hex:String = _text.substr(_pos, 4);
                    if (!/^[0-9a-fA-F]{4}$/.test(hex)) fail();
                    out.push(String.fromCharCode(parseInt(hex, 16)));
                    _pos += 4;
                }
                else fail();
            }
            fail();
            return "";
        }

        private function objectValue(depth:int):Object
        {
            _pos++;
            var result:Object = {};
            whitespace();
            if (_text.charAt(_pos) == "}") { _pos++; return result; }
            while (true)
            {
                whitespace();
                if (_text.charAt(_pos) != "\"") fail();
                var key:String = stringValue();
                whitespace();
                if (_text.charAt(_pos++) != ":") fail();
                result[key] = value(depth);
                whitespace();
                var ch:String = _text.charAt(_pos++);
                if (ch == "}") return result;
                if (ch != ",") fail();
            }
            return result;
        }

        private function arrayValue(depth:int):Array
        {
            _pos++;
            var result:Array = [];
            whitespace();
            if (_text.charAt(_pos) == "]") { _pos++; return result; }
            while (true)
            {
                result.push(value(depth));
                whitespace();
                var ch:String = _text.charAt(_pos++);
                if (ch == "]") return result;
                if (ch != ",") fail();
            }
            return result;
        }
    }
