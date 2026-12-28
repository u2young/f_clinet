import 'package:core_contract/core_contract.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('档位与来源解析：未知值回退到安全默认', () {
    expect(ModelTier.parse('tiny'), ModelTier.tiny);
    expect(ModelTier.parse('light'), ModelTier.light);
    expect(ModelTier.parse('standard'), ModelTier.standard);
    expect(ModelTier.parse(null), ModelTier.standard);
    expect(ModelTier.parse('unknown'), ModelTier.standard);

    expect(ModelSource.parse('imported'), ModelSource.imported);
    expect(ModelSource.parse('downloaded'), ModelSource.downloaded);
    expect(ModelSource.parse(null), ModelSource.bundled);
    expect(ModelSource.parse(42), ModelSource.bundled);
  });

  test('切换状态：忙碌与收敛判定', () {
    expect(const ModelSwitchState().isBusy, isFalse);
    expect(
      const ModelSwitchState(phase: ModelSwitchPhase.validating).isBusy,
      isTrue,
    );
    expect(
      const ModelSwitchState(phase: ModelSwitchPhase.switching).isBusy,
      isTrue,
    );
    expect(
      const ModelSwitchState(phase: ModelSwitchPhase.ready).isSettled,
      isTrue,
    );
    expect(
      const ModelSwitchState(phase: ModelSwitchPhase.rolledBack).isSettled,
      isTrue,
    );
    expect(
      const ModelSwitchState(phase: ModelSwitchPhase.failed).isSettled,
      isTrue,
    );
  });

  test('ModelInfo 体积展示与 copyWith 不影响其他字段', () {
    const ModelInfo info = ModelInfo(
      id: 'qwen3',
      displayName: '主档',
      fileName: 'q.gguf',
      sha256: 'abc',
      quantization: 'Q4_K_M',
      nCtx: 4096,
      license: 'Apache-2.0',
      sizeBytes: 396705472,
      tier: ModelTier.standard,
      parametersB: 0.6,
      family: 'qwen3',
    );
    expect(info.sizeLabel, '378 MB');

    final ModelInfo switched = info.copyWith(isCurrent: true, verified: true);
    expect(switched.isCurrent, isTrue);
    expect(switched.verified, isTrue);
    expect(switched.id, info.id);
    expect(switched.sizeBytes, info.sizeBytes);
    expect(switched.tier, info.tier);
  });
}
