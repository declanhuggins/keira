/**
 * A small, dependency-free Valve KeyValues 1 parser.
 *
 * Steam's libraryfolders.vdf and appworkshop_*.acf files use the same format:
 * quoted or bare key/value pairs, nested objects, and C/C++ style comments.
 * Objects deliberately have a null prototype so untrusted keys such as
 * "__proto__" remain ordinary data.
 */

export const MAX_KEYVALUES_SOURCE_BYTES = 16 * 1024 * 1024;
export const MAX_KEYVALUES_NESTING_DEPTH = 64;
export const MAX_KEYVALUES_ENTRIES = 250_000;

export class KeyValuesSyntaxError extends SyntaxError {
  constructor(message, offset) {
    super(`${message} at character ${offset}`);
    this.name = "KeyValuesSyntaxError";
    this.offset = offset;
  }
}

export class KeyValuesLimitError extends Error {
  constructor(message) {
    super(message);
    this.name = "KeyValuesLimitError";
  }
}

function boundedLimit(value, fallback, hardMaximum, name) {
  const limit = value ?? fallback;
  if (!Number.isSafeInteger(limit) || limit < 1 || limit > hardMaximum) {
    throw new RangeError(`${name} must be between 1 and ${hardMaximum}`);
  }
  return limit;
}

export function parseKeyValues(source, options = {}) {
  if (typeof source !== "string") {
    throw new TypeError("KeyValues input must be a string");
  }
  const maximumSourceBytes = boundedLimit(
    options.maximumSourceBytes,
    MAX_KEYVALUES_SOURCE_BYTES,
    MAX_KEYVALUES_SOURCE_BYTES,
    "maximumSourceBytes",
  );
  const maximumNestingDepth = boundedLimit(
    options.maximumNestingDepth,
    MAX_KEYVALUES_NESTING_DEPTH,
    MAX_KEYVALUES_NESTING_DEPTH,
    "maximumNestingDepth",
  );
  const maximumEntries = boundedLimit(
    options.maximumEntries,
    MAX_KEYVALUES_ENTRIES,
    MAX_KEYVALUES_ENTRIES,
    "maximumEntries",
  );
  if (Buffer.byteLength(source, "utf8") > maximumSourceBytes) {
    throw new KeyValuesLimitError("KeyValues input exceeds its source-byte limit");
  }

  const lexer = new Lexer(source);
  const parser = new Parser(lexer, { maximumNestingDepth, maximumEntries });
  return parser.parseDocument();
}

class Lexer {
  #source;
  #offset = 0;

  constructor(source) {
    this.#source = source;
  }

  next() {
    this.#skipTrivia();
    if (this.#offset >= this.#source.length) return null;

    const offset = this.#offset;
    const character = this.#source[this.#offset];
    if (character === "{") {
      this.#offset += 1;
      return { type: "leftBrace", offset };
    }
    if (character === "}") {
      this.#offset += 1;
      return { type: "rightBrace", offset };
    }
    if (character === '"') {
      return { type: "text", value: this.#readQuoted(), offset };
    }
    return { type: "text", value: this.#readBare(), offset };
  }

  #skipTrivia() {
    while (this.#offset < this.#source.length) {
      const current = this.#source[this.#offset];
      const next = this.#source[this.#offset + 1];

      if (/\s/u.test(current)) {
        this.#offset += 1;
        continue;
      }
      if (current === "/" && next === "/") {
        this.#offset += 2;
        while (
          this.#offset < this.#source.length &&
          this.#source[this.#offset] !== "\n" &&
          this.#source[this.#offset] !== "\r"
        ) {
          this.#offset += 1;
        }
        continue;
      }
      if (current === "/" && next === "*") {
        const start = this.#offset;
        const end = this.#source.indexOf("*/", this.#offset + 2);
        if (end === -1) {
          throw new KeyValuesSyntaxError("Unterminated block comment", start);
        }
        this.#offset = end + 2;
        continue;
      }
      return;
    }
  }

  #readQuoted() {
    const start = this.#offset;
    this.#offset += 1;
    let value = "";

    while (this.#offset < this.#source.length) {
      const character = this.#source[this.#offset];
      this.#offset += 1;
      if (character === '"') return value;
      if (character !== "\\") {
        value += character;
        continue;
      }

      if (this.#offset >= this.#source.length) {
        throw new KeyValuesSyntaxError("Unterminated quoted string", start);
      }
      const escaped = this.#source[this.#offset];
      this.#offset += 1;
      switch (escaped) {
        case '"': value += '"'; break;
        case "\\": value += "\\"; break;
        case "n": value += "\n"; break;
        case "r": value += "\r"; break;
        case "t": value += "\t"; break;
        default:
          // Real-world VDF files occasionally contain unescaped Windows paths.
          // Preserve unknown escape sequences rather than eating the slash.
          value += `\\${escaped}`;
      }
    }
    throw new KeyValuesSyntaxError("Unterminated quoted string", start);
  }

  #readBare() {
    const start = this.#offset;
    while (this.#offset < this.#source.length) {
      const current = this.#source[this.#offset];
      const next = this.#source[this.#offset + 1];
      if (
        /\s/u.test(current) ||
        current === "{" ||
        current === "}" ||
        (current === "/" && (next === "/" || next === "*"))
      ) {
        break;
      }
      this.#offset += 1;
    }

    if (this.#offset === start) {
      throw new KeyValuesSyntaxError("Unexpected token", start);
    }
    return this.#source.slice(start, this.#offset);
  }
}

class Parser {
  #entryCount = 0;
  #lexer;
  #lookahead;
  #hasLookahead = false;
  #maximumEntries;
  #maximumNestingDepth;

  constructor(lexer, { maximumNestingDepth, maximumEntries }) {
    this.#lexer = lexer;
    this.#maximumNestingDepth = maximumNestingDepth;
    this.#maximumEntries = maximumEntries;
  }

  parseDocument() {
    if (this.#peek()?.type === "leftBrace") {
      this.#take();
      const result = this.#parseObject(true, 1);
      const trailing = this.#peek();
      if (trailing) {
        throw new KeyValuesSyntaxError("Expected end of input", trailing.offset);
      }
      return result;
    }
    return this.#parseObject(false, 0);
  }

  #parseObject(requiresClosingBrace, depth) {
    if (depth > this.#maximumNestingDepth) {
      throw new KeyValuesLimitError("KeyValues input exceeds its nesting-depth limit");
    }
    const result = Object.create(null);
    while (true) {
      const keyToken = this.#peek();
      if (!keyToken) {
        if (requiresClosingBrace) {
          throw new KeyValuesSyntaxError("Expected closing brace", -1);
        }
        return result;
      }
      if (keyToken.type === "rightBrace") {
        if (!requiresClosingBrace) {
          throw new KeyValuesSyntaxError("Unexpected closing brace", keyToken.offset);
        }
        this.#take();
        return result;
      }
      if (keyToken.type !== "text") {
        throw new KeyValuesSyntaxError("Expected a key", keyToken.offset);
      }
      this.#take();
      this.#entryCount += 1;
      if (this.#entryCount > this.#maximumEntries) {
        throw new KeyValuesLimitError("KeyValues input exceeds its entry-count limit");
      }

      const valueToken = this.#take();
      if (!valueToken) {
        throw new KeyValuesSyntaxError(`Expected a value for ${keyToken.value}`, -1);
      }
      if (valueToken.type === "text") {
        result[keyToken.value] = valueToken.value;
      } else if (valueToken.type === "leftBrace") {
        result[keyToken.value] = this.#parseObject(true, depth + 1);
      } else {
        throw new KeyValuesSyntaxError(
          `Expected a value for ${keyToken.value}`,
          valueToken.offset,
        );
      }
    }
  }

  #peek() {
    if (!this.#hasLookahead) {
      this.#lookahead = this.#lexer.next();
      this.#hasLookahead = true;
    }
    return this.#lookahead;
  }

  #take() {
    const token = this.#peek();
    this.#lookahead = undefined;
    this.#hasLookahead = false;
    return token;
  }
}
