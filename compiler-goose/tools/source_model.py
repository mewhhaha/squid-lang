import re

# A schema authoring reader, not a Goose checker/compiler. It emits concrete
# record, enum and typed-run codecs; the generated program is the implementation.
# Keep literals opaque when dropping comments and resolving file-local names.
_LITERAL = r"""\"\"\"[\s\S]*?\"\"\"|"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'"""
_TRIVIA = re.compile(_LITERAL + r'|//[^\n]*|/\*[\s\S]*?\*/')
_ALIAS = re.compile(_LITERAL + r'|\bnamespace\s+(\w+)\s*=\s*(\w+)\s*;')
_QUALIFIER = re.compile(_LITERAL + r'|\b(\w+)\s*::')


def clean(source):
    source = _TRIVIA.sub(lambda m: ' ' if m[0].startswith('/') else m[0], source)
    aliases = {}
    for match in _ALIAS.finditer(source):
        if match[1]:
            aliases[match[1]] = aliases.get(match[2], match[2])
    if not aliases:
        return source
    return _QUALIFIER.sub(lambda m: aliases[m[1]] + '::' if m[1] in aliases else m[0], source)


def balanced(s,start,op='{',cl='}'):
 depth=1;i=start+1
 while i<len(s):
  c=s[i]
  if c in '\"\'':
   q=c;i+=1
   while i<len(s):
    if s[i]=='\\':i+=2;continue
    if s[i]==q:break
    i+=1
  elif c==op:depth+=1
  elif c==cl:
   depth-=1
   if depth==0:return i
  i+=1
 raise ValueError('unterminated authoring declaration')
def split(s,sep=','):
 out=[];start=0;i=0;stack=[]
 while i<len(s):
  c=s[i]
  if c in '\"\'':
   q=c;i+=1
   while i<len(s):
    if s[i]=='\\':i+=2;continue
    if s[i]==q:break
    i+=1
  elif c in '[{(<':stack.append(c)
  elif c in ']})>':
   if stack:stack.pop()
  elif c==sep and not stack:out.append(s[start:i].strip());start=i+1
  i+=1
 if s[start:].strip():out.append(s[start:].strip())
 return out
def fields(body):
 result=[]
 for item in split(body):
  name,ty=item.split(':',1);ty=split(ty,'=')[0].strip()
  result.append((name.strip(),ty))
 return result


def adapter_inputs(source):
    """Keep declarations and hook signatures, skipping ordinary function bodies.

    The generators also discover type names and JSON namespaces in *raw*
    text. Include those observations even inside comments and literals.
    """
    raw_names = re.findall(r'\b(?:struct|enum|type)\s+(\w+)|fn\s+(squid_\w+)::squidJsonWrite', source)
    text = clean(source)
    parts = []
    end = 0
    for head in re.finditer(r'(?m)^(?:(?:recursive|inline) )*fn\s+[\w:]+[^;{}]*\{', text):
        if head.start() < end:
            continue
        try:
            close = balanced(text, head.end() - 1)
        except ValueError:
            return source
        # The model readers use regex searches even within literals. Keep
        # any body that could contain a declaration visible to those readers.
        if re.search(r'namespace\s|\b(?:struct|enum|type|fn|import)\s', text[head.end():close]):
            continue
        parts.append(text[end:head.end()])
        end = close
    parts.append(text[end:])
    return raw_names, ''.join(parts).strip()
