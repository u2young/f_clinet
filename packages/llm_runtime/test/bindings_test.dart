import 'package:flutter_test/flutter_test.dart';
import 'package:llm_runtime/llm_runtime.dart';

import 'test_support.dart';

void main() {
  group('FFI 绑定', () {
    test('动态库可打开并解析符号', () {
      final LlmNative native = LlmNative.open();
      expect(native.errorString(LlmErrorCode.cancelled.code), 'generation cancelled');
      expect(native.errorString(LlmErrorCode.modelMissing.code), contains('model'));
    });

    test('错误码映射与 native 一致', () {
      expect(LlmErrorCode.fromCode(0), LlmErrorCode.ok);
      expect(LlmErrorCode.fromCode(1), LlmErrorCode.modelMissing);
      expect(LlmErrorCode.fromCode(2), LlmErrorCode.modelLoad);
      expect(LlmErrorCode.fromCode(6), LlmErrorCode.cancelled);
      expect(LlmErrorCode.fromCode(999), LlmErrorCode.unknown);
    });
  }, skip: skipUnlessWindows);
}
