"""Independent standard-library oracle for OSS/COS signing and S3 encoded-path fixtures.
Does not run plugin JS or network.
"""
import hashlib
import hmac
import base64
import json
from pathlib import Path
from urllib.parse import quote

key = b"aliyun_v4yourAccessKeySecret"
for message in [b"20250411", b"cn-hangzhou", b"oss", b"aliyun_v4_request"]:
    key = hmac.new(key, message, hashlib.sha256).digest()
assert key.hex() == "8a01ff4efcc65ca2cbc75375045c61ab5f3fa8b9a2d84f0add27ef16a25feb3c"
string_to_sign = (
    "OSS4-HMAC-SHA256\n20250411T064124Z\n20250411/cn-hangzhou/oss/aliyun_v4_request\n"
    "c46d96390bdbc2d739ac9363293ae9d710b14e48081fcb22cd8ad54b63136eca"
)
assert hmac.new(key, string_to_sign.encode(), hashlib.sha256).hexdigest() == (
    "d3694c2dfc5371ee6acd35e88c4871ac95a7ba01d3a2f476768fe61218590097"
)

headers = {
    "host": "examplebucket-1250000000.cos.ap-beijing.myqcloud.com",
    "content-type": "image/png",
    "content-md5": "kAFQmDzST7DWlj99KOF/cg==",
    "x-cos-security-token": "test/session+token=",
}
pairs = "&".join(quote(name, safe="-_.~").lower() + "=" + quote(value, safe="-_.~")
                 for name, value in sorted(headers.items()))
canonical = "put\n/照片/my image+%.png\n\n" + pairs + "\n"
key_time = "1600000000;1600000960"
key_text = hmac.new(b"test-secret", key_time.encode(), hashlib.sha1).hexdigest()
string_to_sign = "sha1\n" + key_time + "\n" + hashlib.sha1(canonical.encode()).hexdigest() + "\n"
assert hmac.new(key_text.encode(), string_to_sign.encode(), hashlib.sha1).hexdigest() == (
    "91c1f431f2907351fde085a79fea17b564b2f1c7"
)
# An encoded URL base must preserve spaces, Unicode, percent bytes and literal %2F.
# urllib encodes the decoded object path independently of the JS URL helpers.
path = quote("/prefix space/照片/%/%2F/folder/照片 +%.png", safe="/-_.~")
assert path == "/prefix%20space/%E7%85%A7%E7%89%87/%25/%252F/folder/%E7%85%A7%E7%89%87%20%2B%25.png"
payload = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
headers = {"content-type": "image/png", "host": "bucket.storage.example",
           "x-amz-content-sha256": payload, "x-amz-date": "20200913T122740Z"}
canonical_headers = "".join(name + ":" + headers[name] + "\n" for name in sorted(headers))
canonical = "\n".join(["PUT", path, "", canonical_headers, ";".join(sorted(headers)), payload])
string_to_sign = "\n".join(["AWS4-HMAC-SHA256", "20200913T122740Z",
                            "20200913/us-east-1/s3/aws4_request", hashlib.sha256(canonical.encode()).hexdigest()])
key = b"AWS4test-secret"
for message in [b"20200913", b"us-east-1", b"s3", b"aws4_request"]:
    key = hmac.new(key, message, hashlib.sha256).digest()
assert hmac.new(key, string_to_sign.encode(), hashlib.sha256).hexdigest() == (
    "909940b32f0b26142d1c0661008b32466f52537cef018a823d647d11529d0021"
)
# Current S3 0.1.6 adds Content-MD5; keep the archived 0.1.5 answer above.
headers['content-md5'] = base64.b64encode(hashlib.md5(b'abc').digest()).decode()
canonical_headers = ''.join(name + ':' + headers[name] + '\n' for name in sorted(headers))
canonical = '\n'.join(['PUT', path, '', canonical_headers, ';'.join(sorted(headers)), payload])
string_to_sign = '\n'.join(['AWS4-HMAC-SHA256', '20200913T122740Z',
                            '20200913/us-east-1/s3/aws4_request', hashlib.sha256(canonical.encode()).hexdigest()])
assert hmac.new(key, string_to_sign.encode(), hashlib.sha256).hexdigest() == (
    '052209972d49fb6c17c9977d75cc5ae0ad4dd5f6269d42f0db794e0451efdcf2'
)

# Binary payload, Unicode object key, explicit port, temporary credentials and MD5.
# This oracle neither invokes the plugin nor shares its canonicalizer.
s3 = json.loads((Path(__file__).parent / 'fixtures/s3-put-md5.json').read_text())
body = bytes.fromhex(s3['bodyHex'])
assert hashlib.sha256(body).hexdigest() == s3['sha256']
assert hashlib.md5(body).hexdigest() == s3['md5']
assert base64.b64encode(hashlib.md5(body).digest()).decode() == s3['contentMD5']
headers = {'host': 'bucket.storage.example:9443', 'content-type': 'image/png',
           'content-md5': s3['contentMD5'], 'x-amz-date': s3['timestamp'],
           'x-amz-content-sha256': s3['sha256'], 'x-amz-security-token': s3['sessionToken']}
canonical = '\n'.join(['PUT', quote('/bucket/' + s3['objectKey'], safe='/-_.~'), '',
                       ''.join(name + ':' + headers[name] + '\n' for name in sorted(headers)),
                       ';'.join(sorted(headers)), s3['sha256']])
assert hashlib.sha256(canonical.encode()).hexdigest() == s3['canonicalSHA256']
string_to_sign = '\n'.join(['AWS4-HMAC-SHA256', s3['timestamp'],
                            '20200913/us-east-1/s3/aws4_request', s3['canonicalSHA256']])
key = ('AWS4' + s3['secretKey']).encode()
for message in ['20200913', s3['region'], 's3', 'aws4_request']:
    key = hmac.new(key, message.encode(), hashlib.sha256).digest()
assert hmac.new(key, string_to_sign.encode(), hashlib.sha256).hexdigest() == s3['signature']
print("Independent OSS, COS and S3 encoded-path fixtures verified")

# Shared immutable fixtures are exercised by both the Node authoring helpers and
# the actual Swift/CryptoKit bridge. Python provides a separate implementation.
vectors = json.loads((Path(__file__).parent / 'fixtures/crypto-vectors.json').read_text())
rfc4231 = {
    ('sha384', 'rfc4231-case1'): 'afd03944d84895626b0825f4ab46907f15f9dadbe4101ec682aa034c7cebc59cfaea9ea9076ede7f4af152e8b2fa9cb6',
    ('sha512', 'rfc4231-case1'): '87aa7cdea5ef619d4ff0b4241a1d6cb02379f4e2ce4ec2787ad0b30545e17cdedaa833b7d6b8a702038b274eaea3f4e4be9d914eeb61f1702e696c203a126854',
    ('sha384', 'rfc4231-case6'): '4ece084485813e9088d2c63a041bc5b44f9ef1012a2b588f3cd11f05033ac4c60c2ef6ab4030fe8296248df163f44952',
    ('sha512', 'rfc4231-case6'): '80b24263c7c1a3ebb71493c1dd7be8b49b46d1f41b4aeec1121b013783f8f3526b56d037e05f2598bd0fd2215d6a1e5295e64f73f63f0aec8b915a985d786598',
}
for vector in vectors:
    key = vector['key'].encode() if vector['keyEncoding'] == 'utf8' else (
        bytes.fromhex(vector['key']) if vector['keyEncoding'] == 'hex' else base64.b64decode(vector['key'], validate=True))
    message = vector['message'].encode()
    digest = hashlib.new(vector['algorithm'], message).digest()
    signature = hmac.new(key, message, vector['algorithm']).digest()
    assert digest.hex() == vector['digestHex']
    assert base64.b64encode(digest).decode() == vector['digestBase64']
    assert signature.hex() == vector['hmacHex']
    assert base64.b64encode(signature).decode() == vector['hmacBase64']
    if (vector['algorithm'], vector['name']) in rfc4231:
        assert signature.hex() == rfc4231[(vector['algorithm'], vector['name'])]
print(f"Independent SHA-384/512 fixtures verified: {len(vectors)} (including RFC 4231)")

# HMAC key byte decoding must not reinterpret malformed hex as signed integers.
# Valid vectors retain the existing native results, checked with a second oracle.
hmac_keys = json.loads((Path(__file__).parent / 'fixtures/hmac-key-encoding.json').read_text())
for vector in hmac_keys['valid']:
    signature = hmac.new(bytes.fromhex(vector['key']), vector['message'].encode(), vector['algorithm']).digest()
    assert signature.hex() == vector['hex']
    assert base64.b64encode(signature).decode() == vector['base64']
print(f"Independent HMAC key-encoding fixtures verified: {len(hmac_keys['valid'])}")

# Exact binary messages include invalid UTF-8, every octet and RFC 4231 case3/4.
byte_auth = json.loads((Path(__file__).parent / 'fixtures/byte-auth-vectors.json').read_text())
for vector in byte_auth['vectors']:
    key, message = bytes.fromhex(vector['key']), bytes.fromhex(vector['message'])
    assert hashlib.new(vector['algorithm'], message).hexdigest() == vector['digestHex']
    assert hmac.new(key, message, vector['algorithm']).hexdigest() == vector['hmacHex']
for case, expected in [('rfc4231-case3', '773ea91e36800e46854db8ebd09181a72959098b3ef8c122d9635514ced565fe'),
                       ('rfc4231-case4', '82558a389a443c0ea4cc819899f2083a85f0faa3e578f8077a2e3ff46729665b')]:
    assert next(v for v in byte_auth['vectors'] if v['name'] == case and v['algorithm'] == 'sha256')['hmacHex'] == expected
boundary = byte_auth['boundary']
data = bytes([boundary['byte']]) * boundary['byteCount']
assert hashlib.new(boundary['algorithm'], data).hexdigest() == boundary['digestHex']
assert hmac.new(data, data, boundary['algorithm']).hexdigest() == boundary['hmacHex']
chain = byte_auth['chain']
assert hashlib.sha256(bytes.fromhex(chain['plaintext'])).hexdigest() == chain['digestHex']
assert hmac.new(bytes.fromhex(chain['hmacKey']), bytes.fromhex(chain['plaintext']), 'sha256').hexdigest() == chain['hmacHex']
assert base64.b64encode(hmac.new(bytes.fromhex(chain['hmacKey']), bytes([0xaa]) * 32, 'sha256').digest()).decode() == chain['requestHMACBase64']
print(f"Independent binary digest/HMAC fixtures verified: {len(byte_auth['vectors'])} plus 32768-byte boundary")

# RFC 5869 Appendix A.1–A.3 fixed answers, independent stdlib extract/expand.
hkdf_vectors = json.loads((Path(__file__).parent / 'fixtures/hkdf-vectors.json').read_text())
for vector in hkdf_vectors:
    salt = bytes.fromhex(vector['salt']) or bytes(32)
    prk = hmac.new(salt, bytes.fromhex(vector['ikm']), hashlib.sha256).digest()
    output = previous = b''
    for counter in range(1, (vector['length'] + 31) // 32 + 1):
        previous = hmac.new(prk, previous + bytes.fromhex(vector['info']) + bytes([counter]), hashlib.sha256).digest()
        output += previous
    assert output[:vector['length']].hex() == vector['okm']
print(f"Independent RFC 5869 SHA-256 fixtures verified: {len(hkdf_vectors)}")

# Verify the fixed OpenSSL signatures using only public RSA integers and Python
# modular exponentiation; no OpenSSL/Node/native signing code is called here.
rsa_vectors = json.loads((Path(__file__).parent / 'fixtures/rsa-vectors.json').read_text())
for vector in rsa_vectors:
    modulus = int(vector['modulusHex'], 16)
    exponent = vector['publicExponent']
    size = (modulus.bit_length() + 7) // 8
    recovered = pow(int(vector['signatureHex'], 16), exponent, modulus).to_bytes(size, 'big')
    digest_info = bytes.fromhex('3031300d060960864801650304020105000420') + hashlib.sha256(vector['message'].encode()).digest()
    expected = b'\x00\x01' + b'\xff' * (size - len(digest_info) - 3) + b'\x00' + digest_info
    assert recovered == expected
    assert base64.b64encode(bytes.fromhex(vector['signatureHex'])).decode() == vector['signatureBase64']
print(f"Independent public-integer RSA PKCS1v1.5 SHA-256 verification: {len(rsa_vectors)}")

# Independent remote-delete signing vectors for S3, OSS, COS, and Qiniu Kodo RS V2.
empty_sha256 = hashlib.sha256(b"").hexdigest()
assert empty_sha256 == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
del_path = quote("/folder/照片 +%.png", safe="/-_.~")
s3_del_headers = {"host": "bucket.storage.example", "x-amz-content-sha256": empty_sha256, "x-amz-date": "20200913T122740Z"}
s3_del_canonical = "\n".join(["DELETE", del_path, "", "".join(f"{k}:{s3_del_headers[k]}\n" for k in sorted(s3_del_headers)), ";".join(sorted(s3_del_headers)), empty_sha256])
s3_del_sts = "\n".join(["AWS4-HMAC-SHA256", "20200913T122740Z", "20200913/us-east-1/s3/aws4_request", hashlib.sha256(s3_del_canonical.encode()).hexdigest()])
s3_del_key = b"AWS4test-secret"
for m in [b"20200913", b"us-east-1", b"s3", b"aws4_request"]:
    s3_del_key = hmac.new(s3_del_key, m, hashlib.sha256).digest()
assert hmac.new(s3_del_key, s3_del_sts.encode(), hashlib.sha256).hexdigest() == "2e19f9a9e4ff63efc9b3254828780ef33bd20b4be5922a24f15874d407f34c5d"

oss_del_headers = {"x-oss-content-sha256": "UNSIGNED-PAYLOAD", "x-oss-date": "20200913T122740Z"}
oss_del_canonical = "\n".join(["DELETE", f"/examplebucket{del_path}", "", "".join(f"{k}:{oss_del_headers[k]}\n" for k in sorted(oss_del_headers)), "", "UNSIGNED-PAYLOAD"])
oss_del_sts = "\n".join(["OSS4-HMAC-SHA256", "20200913T122740Z", "20200913/cn-hangzhou/oss/aliyun_v4_request", hashlib.sha256(oss_del_canonical.encode()).hexdigest()])
oss_del_key = b"aliyun_v4test-secret"
for m in [b"20200913", b"cn-hangzhou", b"oss", b"aliyun_v4_request"]:
    oss_del_key = hmac.new(oss_del_key, m, hashlib.sha256).digest()
assert hmac.new(oss_del_key, oss_del_sts.encode(), hashlib.sha256).hexdigest() == "065100e3818601a8c78f3afafa1a02e90eedc8443a5771ed0bce6a7b7c821ed0"

cos_del_canonical = "delete\n/folder/照片 +%.png\n\nhost=bucket.storage.example\n"
cos_del_key_time = "1600000000;1600000960"
cos_del_sign_key = hmac.new(b"test-secret", cos_del_key_time.encode(), hashlib.sha1).hexdigest()
cos_del_sts = f"sha1\n{cos_del_key_time}\n{hashlib.sha1(cos_del_canonical.encode()).hexdigest()}\n"
assert hmac.new(cos_del_sign_key.encode(), cos_del_sts.encode(), hashlib.sha1).hexdigest() == "876084ed825617a9d8e3494e61c039d2f07b33ef"

qiniu_entry = base64.urlsafe_b64encode("examplebucket:folder/照片 +%.png".encode()).decode()
assert qiniu_entry == "ZXhhbXBsZWJ1Y2tldDpmb2xkZXIv54Wn54mHICslLnBuZw=="
qiniu_del_signing = f"POST /delete/{qiniu_entry}\nHost: rs.qiniuapi.com\n\n"
qiniu_del_sig = base64.urlsafe_b64encode(hmac.new(b"test-secret", qiniu_del_signing.encode(), hashlib.sha1).digest()).decode()
assert f"Qiniu test-access:{qiniu_del_sig}" == "Qiniu test-access:wBJzh_W72YSzKdR59PnPSrXtnyA="
print("Independent S3, OSS, COS and Qiniu remote-delete fixtures verified")
