import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:frontend/core/network/token_storage.dart';
import 'package:frontend/services/api_service.dart';
import 'package:frontend/services/error_mapper.dart';
import 'package:frontend/state/profile_selection.dart';
import 'package:frontend/theme/app_colors.dart';
import 'package:frontend/theme/app_spacing.dart';
import 'package:frontend/widgets/widgets.dart';
import 'package:frontend/widgets/profile_context_banner.dart';

String medicalRecordEnumLabel(
  String? value, {
  String fallback = 'Không xác định',
}) => switch (value) {
  'MILD' => 'Nhẹ',
  'MODERATE' => 'Trung bình',
  'SEVERE' => 'Nặng',
  'ACTIVE' => 'Đang dùng',
  'COMPLETED' => 'Đã hoàn tất',
  'DISCONTINUED' => 'Đã ngừng',
  _ => fallback,
};

class MedicalRecordSectionSelector extends StatelessWidget {
  const MedicalRecordSectionSelector({
    super.key,
    required this.selectedSection,
    required this.onSelected,
  });

  final int selectedSection;
  final ValueChanged<int> onSelected;

  @override
  Widget build(BuildContext context) => Wrap(
    spacing: AppSpacing.x1,
    runSpacing: AppSpacing.x1,
    children: [
      for (final item in const [
        (0, 'Tài liệu', Icons.folder_outlined),
        (1, 'Dị ứng', Icons.warning_amber_outlined),
        (2, 'Thuốc', Icons.medication_outlined),
        (3, 'Xét nghiệm', Icons.biotech_outlined),
        (4, 'Bệnh sử', Icons.medical_information_outlined),
      ])
        ChoiceChip(
          avatar: Icon(item.$3, size: 18),
          label: Text(item.$2),
          selected: selectedSection == item.$1,
          onSelected: (_) => onSelected(item.$1),
        ),
    ],
  );
}

class MedicalRecordsScreen extends StatefulWidget {
  const MedicalRecordsScreen({super.key});

  @override
  State<MedicalRecordsScreen> createState() => _MedicalRecordsScreenState();
}

class _MedicalRecordsScreenState extends State<MedicalRecordsScreen> {
  static const _teal = AppColors.primary;

  List<Map<String, dynamic>> _profiles = [];
  List<Map<String, dynamic>> _documents = [];
  List<Map<String, dynamic>> _allergies = [];
  List<Map<String, dynamic>> _medications = [];
  List<Map<String, dynamic>> _labResults = [];
  List<Map<String, dynamic>> _histories = [];
  String? _profileId;
  int _section = 0;
  bool _isLoading = true;
  bool _isUploading = false;
  bool _isSavingRecord = false;
  String? _recordError;
  String? _error;
  int _loadRequestId = 0;
  ProfileSelectionController? _profileSelection;

  @override
  void initState() {
    super.initState();
    _loadData();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final selection = ProfileSelectionScope.of(context);
    if (identical(selection, _profileSelection)) return;
    _profileSelection?.removeListener(_onProfileSelectionChanged);
    _profileSelection = selection;
    selection.addListener(_onProfileSelectionChanged);
  }

  void _onProfileSelectionChanged() {
    final selectedProfileId = _profileSelection?.selectedProfileId;
    if (!mounted || selectedProfileId == _profileId) {
      return;
    }
    setState(() {
      _profileId = selectedProfileId;
      if (selectedProfileId == null) _profiles = [];
      _documents = [];
      _allergies = [];
      _medications = [];
      _labResults = [];
      _histories = [];
      _error = null;
      _recordError = null;
      _isLoading = selectedProfileId != null;
    });
    if (selectedProfileId != null) {
      _loadData();
    } else {
      ++_loadRequestId;
    }
  }

  Future<void> _loadData() async {
    final requestId = ++_loadRequestId;
    setState(() {
      _isLoading = true;
      _error = null;
    });
    try {
      final profiles = await ApiService.fetchProfiles();
      if (!mounted || requestId != _loadRequestId) return;
      final selection = ProfileSelectionScope.of(context);
      selection.setProfiles(profiles);
      final currentProfileId = selection.selectedProfileId;
      final selectedProfileId =
          profiles.any(
            (profile) => profile['id']?.toString() == currentProfileId,
          )
          ? currentProfileId
          : (profiles.where(isCurrentUserProfile).firstOrNull ??
                    profiles.firstOrNull)?['id']
                ?.toString();
      final documents = await ApiService.fetchMedicalDocuments(
        profileId: selectedProfileId,
      );
      final allergies = selectedProfileId == null
          ? <Map<String, dynamic>>[]
          : await ApiService.fetchAllergies(profileId: selectedProfileId);
      final medications = selectedProfileId == null
          ? <Map<String, dynamic>>[]
          : await ApiService.fetchMedications(profileId: selectedProfileId);
      final labResults = selectedProfileId == null
          ? <Map<String, dynamic>>[]
          : await ApiService.fetchLabResults(profileId: selectedProfileId);
      final histories = selectedProfileId == null
          ? <Map<String, dynamic>>[]
          : await ApiService.fetchMedicalHistories(
              profileId: selectedProfileId,
            );
      if (!mounted ||
          requestId != _loadRequestId ||
          selectedProfileId != selection.selectedProfileId) {
        return;
      }
      if (selectedProfileId != null) {
        selection.selectProfileId(selectedProfileId);
      }
      setState(() {
        _profiles = profiles;
        _profileId = selectedProfileId;
        _documents = documents;
        _allergies = allergies;
        _medications = medications;
        _labResults = labResults;
        _histories = histories;
        _recordError = null;
        _isLoading = false;
      });
    } catch (error) {
      if (!mounted || requestId != _loadRequestId) return;
      setState(() {
        _error = ErrorMapper.toUserMessage(error.toString());
        _isLoading = false;
      });
    }
  }

  Future<void> _selectProfile(String? id) async {
    if (id == null || id == _profileId) return;
    ProfileSelectionScope.of(context).selectProfileId(id);
  }

  @override
  void dispose() {
    _profileSelection?.removeListener(_onProfileSelectionChanged);
    super.dispose();
  }

  Future<void> _uploadDocument() async {
    if (_profileId == null || _isUploading) return;
    final selection = await FilePicker.pickFiles(
      dialogTitle: 'Chọn ảnh hồ sơ y tế',
      type: FileType.image,
    );
    if (selection.isEmpty || !mounted) return;
    final file = selection.first;
    final fileSize = await file.length();
    if (!mounted) return;
    if (fileSize == null) {
      _showMessage('Không đọc được kích thước ảnh đã chọn.');
      return;
    }
    if (fileSize > 10 * 1024 * 1024) {
      _showMessage('Tệp phải nhỏ hơn hoặc bằng 10 MB.');
      return;
    }

    final metadata =
        await showDialog<({String title, String type, String description})>(
          context: context,
          builder: (context) => const _DocumentMetadataDialog(),
        );
    if (metadata == null || !mounted) return;

    setState(() => _isUploading = true);
    try {
      final uploadedDocument = await ApiService.uploadMedicalDocument(
        profileId: _profileId!,
        documentType: metadata.type,
        title: metadata.title,
        description: metadata.description,
        fileName: file.name,
        fileBytes: await file.readAsBytes(),
      );
      if (!mounted) return;
      setState(() {
        _documents = [
          uploadedDocument,
          ..._documents.where(
            (document) => document['id'] != uploadedDocument['id'],
          ),
        ];
      });
      _showMessage('Đã tải tài liệu lên.');
    } catch (error) {
      if (mounted) {
        _showMessage(ErrorMapper.toUserMessage(error.toString()));
      }
    } finally {
      if (mounted) setState(() => _isUploading = false);
    }
  }

  Future<void> _downloadDocument(Map<String, dynamic> document) async {
    try {
      final bytes = await ApiService.downloadMedicalDocument(
        document['id'].toString(),
      );
      if (!mounted) return;
      final fileName =
          document['file_name']?.toString() ??
          '${document['title'] ?? 'medical-document'}.pdf';
      final extension = fileName.split('.').last.toLowerCase();
      final mimeType = switch (extension) {
        'jpg' || 'jpeg' => 'image/jpeg',
        'png' => 'image/png',
        _ => 'application/pdf',
      };
      final saved = await FilePicker.saveFile(
        fileName: fileName,
        bytes: bytes,
        mimeType: mimeType,
        dialogTitle: 'Lưu tài liệu y tế',
      );
      if (mounted && saved != null) {
        _showMessage('Đã lưu tài liệu xuống thiết bị.');
      }
    } catch (error) {
      if (mounted) {
        _showMessage(ErrorMapper.toUserMessage(error.toString()));
      }
    }
  }

  bool _isImageDocument(Map<String, dynamic> document) {
    final name = (document['file_name'] ?? document['file_url'] ?? '')
        .toString()
        .split('?')
        .first
        .toLowerCase();
    return name.endsWith('.jpg') ||
        name.endsWith('.jpeg') ||
        name.endsWith('.png');
  }

  Future<void> _previewDocument(Map<String, dynamic> document) async {
    final token = await TokenStorage.getAccessToken();
    if (!mounted) return;
    if (token == null || token.isEmpty) {
      _showMessage('Phiên đăng nhập đã hết hạn. Vui lòng đăng nhập lại.');
      return;
    }
    final documentId = document['id']?.toString();
    if (documentId == null || documentId.isEmpty) {
      _showMessage('Không tìm thấy mã tài liệu.');
      return;
    }
    final imageUrl =
        '${ApiService.baseUrl}/medical-records/documents/$documentId/download/';
    await showDialog<void>(
      context: context,
      barrierColor: Colors.black87,
      builder: (dialogContext) => Dialog(
        backgroundColor: AppColors.textPrimary,
        insetPadding: const EdgeInsets.all(AppSpacing.x4),
        child: SizedBox(
          width: 900,
          height: MediaQuery.sizeOf(dialogContext).height * 0.82,
          child: Column(
            children: [
              ListTile(
                title: Text(
                  document['title']?.toString() ?? 'Ảnh hồ sơ y tế',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(
                    context,
                  ).textTheme.titleMedium?.copyWith(color: AppColors.surface),
                ),
                trailing: IconButton(
                  tooltip: 'Đóng',
                  onPressed: () => Navigator.pop(dialogContext),
                  icon: const Icon(Icons.close, color: AppColors.surface),
                ),
              ),
              Expanded(
                child: InteractiveViewer(
                  minScale: 0.5,
                  maxScale: 5,
                  child: Center(
                    child: Image.network(
                      imageUrl,
                      headers: {'Authorization': 'Bearer $token'},
                      fit: BoxFit.contain,
                      loadingBuilder: (context, child, progress) =>
                          progress == null
                          ? child
                          : const Center(
                              child: CircularProgressIndicator(
                                color: AppColors.surface,
                              ),
                            ),
                      errorBuilder: (context, error, stackTrace) => Padding(
                        padding: const EdgeInsets.all(AppSpacing.x6),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.broken_image_outlined,
                              color: AppColors.surface.withValues(alpha: .75),
                              size: 48,
                            ),
                            SizedBox(height: 12),
                            Text(
                              'Không thể tải ảnh xem trước. Hãy kiểm tra kết nối hoặc tải tệp xuống.',
                              textAlign: TextAlign.center,
                              style: Theme.of(context).textTheme.bodyMedium
                                  ?.copyWith(
                                    color: AppColors.surface.withValues(
                                      alpha: .75,
                                    ),
                                  ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _deleteDocument(Map<String, dynamic> document) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Xóa tài liệu?'),
        content: Text('Tài liệu "${document['title']}" sẽ bị xóa vĩnh viễn.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Hủy'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Xóa'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      await ApiService.deleteMedicalDocument(document['id'].toString());
      if (!mounted) return;
      setState(() {
        _documents.removeWhere((item) => item['id'] == document['id']);
      });
      _showMessage('Đã xóa tài liệu.');
    } catch (error) {
      if (mounted) {
        _showMessage(ErrorMapper.toUserMessage(error.toString()));
      }
    }
  }

  void _showMessage(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Map<String, dynamic>? get _selectedProfile => _profiles
      .where((profile) => profile['id']?.toString() == _profileId)
      .firstOrNull;

  // Medical record mutation endpoints require edit permission. Shared
  // VIEW_AND_LOG grants measurement creation only, not medical-record edits.
  bool get _canEditRecords => _selectedProfile?['viewer_role'] == 'OWNER';

  Future<void> _editRecord({
    required bool allergy,
    Map<String, dynamic>? existing,
  }) async {
    final profileId = _profileId;
    if (!_canEditRecords || profileId == null || _isSavingRecord) return;
    final draft = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (_) =>
          _MedicalRecordFormDialog(allergy: allergy, initial: existing),
    );
    if (draft == null || !mounted) return;
    setState(() {
      _isSavingRecord = true;
      _recordError = null;
    });
    try {
      final id = existing?['id']?.toString();
      if (allergy) {
        if (id == null) {
          await ApiService.createAllergy(draft, profileId: profileId);
        } else {
          await ApiService.updateAllergy(id, draft, profileId: profileId);
        }
        final records = await ApiService.fetchAllergies(profileId: profileId);
        if (!mounted || profileId != _profileId) return;
        _allergies = records;
      } else {
        if (id == null) {
          await ApiService.createMedication(draft, profileId: profileId);
        } else {
          await ApiService.updateMedication(id, draft, profileId: profileId);
        }
        final records = await ApiService.fetchMedications(profileId: profileId);
        if (!mounted || profileId != _profileId) return;
        _medications = records;
      }
      if (!mounted || profileId != _profileId) return;
      setState(() {});
      _showMessage(allergy ? 'Đã lưu thông tin dị ứng.' : 'Đã lưu thuốc.');
    } catch (error) {
      if (!mounted || profileId != _profileId) return;
      setState(
        () => _recordError = ErrorMapper.toUserMessage(error.toString()),
      );
    } finally {
      if (mounted) setState(() => _isSavingRecord = false);
    }
  }

  Future<void> _deleteRecord({
    required bool allergy,
    required Map<String, dynamic> record,
  }) async {
    final profileId = _profileId;
    final id = record['id']?.toString();
    if (!_canEditRecords || profileId == null || id == null) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(allergy ? 'Xóa dị ứng?' : 'Xóa thuốc?'),
        content: const Text('Bản ghi này sẽ bị xóa khỏi hồ sơ.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Hủy'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Xóa'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() {
      _isSavingRecord = true;
      _recordError = null;
    });
    try {
      if (allergy) {
        await ApiService.deleteAllergy(id);
        final records = await ApiService.fetchAllergies(profileId: profileId);
        if (!mounted || profileId != _profileId) return;
        _allergies = records;
      } else {
        await ApiService.deleteMedication(id);
        final records = await ApiService.fetchMedications(profileId: profileId);
        if (!mounted || profileId != _profileId) return;
        _medications = records;
      }
      if (!mounted || profileId != _profileId) return;
      setState(() {});
      _showMessage(allergy ? 'Đã xóa dị ứng.' : 'Đã xóa thuốc.');
    } catch (error) {
      if (mounted && profileId == _profileId) {
        setState(
          () => _recordError = ErrorMapper.toUserMessage(error.toString()),
        );
      }
    } finally {
      if (mounted) setState(() => _isSavingRecord = false);
    }
  }

  Future<void> _editStructuredRecord({
    required bool labResult,
    Map<String, dynamic>? existing,
  }) async {
    final profileId = _profileId;
    if (!_canEditRecords || profileId == null || _isSavingRecord) return;
    final draft = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (_) =>
          LabHistoryFormDialog(labResult: labResult, initial: existing),
    );
    if (draft == null || !mounted) return;
    setState(() {
      _isSavingRecord = true;
      _recordError = null;
    });
    try {
      final id = existing?['id']?.toString();
      if (labResult) {
        if (id == null) {
          await ApiService.createLabResult(draft, profileId: profileId);
        } else {
          await ApiService.updateLabResult(id, draft, profileId: profileId);
        }
        final rows = await ApiService.fetchLabResults(profileId: profileId);
        if (!mounted || profileId != _profileId) return;
        _labResults = rows;
      } else {
        if (id == null) {
          await ApiService.createMedicalHistory(draft, profileId: profileId);
        } else {
          await ApiService.updateMedicalHistory(
            id,
            draft,
            profileId: profileId,
          );
        }
        final rows = await ApiService.fetchMedicalHistories(
          profileId: profileId,
        );
        if (!mounted || profileId != _profileId) return;
        _histories = rows;
      }
      if (!mounted || profileId != _profileId) return;
      setState(() {});
      _showMessage(
        labResult ? 'Đã lưu kết quả xét nghiệm.' : 'Đã lưu bệnh sử.',
      );
    } catch (error) {
      if (mounted && profileId == _profileId) {
        setState(
          () => _recordError = ErrorMapper.toUserMessage(error.toString()),
        );
      }
    } finally {
      if (mounted) setState(() => _isSavingRecord = false);
    }
  }

  Future<void> _deleteStructuredRecord({
    required bool labResult,
    required Map<String, dynamic> record,
  }) async {
    final profileId = _profileId;
    final id = record['id']?.toString();
    if (!_canEditRecords ||
        profileId == null ||
        id == null ||
        _isSavingRecord) {
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(labResult ? 'Xóa xét nghiệm?' : 'Xóa bệnh sử?'),
        content: const Text('Bản ghi này sẽ bị xóa khỏi hồ sơ.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Hủy'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Xóa'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() {
      _isSavingRecord = true;
      _recordError = null;
    });
    try {
      if (labResult) {
        await ApiService.deleteLabResult(id);
        final rows = await ApiService.fetchLabResults(profileId: profileId);
        if (!mounted || profileId != _profileId) return;
        _labResults = rows;
      } else {
        await ApiService.deleteMedicalHistory(id);
        final rows = await ApiService.fetchMedicalHistories(
          profileId: profileId,
        );
        if (!mounted || profileId != _profileId) return;
        _histories = rows;
      }
      if (!mounted || profileId != _profileId) return;
      setState(() {});
      _showMessage(
        labResult ? 'Đã xóa kết quả xét nghiệm.' : 'Đã xóa bệnh sử.',
      );
    } catch (error) {
      if (mounted && profileId == _profileId) {
        setState(
          () => _recordError = ErrorMapper.toUserMessage(error.toString()),
        );
      }
    } finally {
      if (mounted) setState(() => _isSavingRecord = false);
    }
  }

  Widget _structuredRecordsSection({required bool labResult}) {
    final records = labResult ? _labResults : _histories;
    final title = labResult ? 'Xét nghiệm' : 'Bệnh sử';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(child: SectionHeader(title: title)),
            if (_canEditRecords)
              FilledButton.icon(
                onPressed: _isSavingRecord
                    ? null
                    : () => _editStructuredRecord(labResult: labResult),
                icon: const Icon(Icons.add),
                label: Text(labResult ? 'Thêm xét nghiệm' : 'Thêm bệnh sử'),
              ),
          ],
        ),
        if (!_canEditRecords)
          const Text('Hồ sơ này chỉ cho phép xem thông tin y tế.'),
        if (_isSavingRecord) const LinearProgressIndicator(),
        if (_recordError != null)
          ErrorState(message: _recordError!, onRetry: _loadData)
        else if (records.isEmpty)
          EmptyState(
            icon: labResult
                ? Icons.biotech_outlined
                : Icons.medical_information_outlined,
            title: labResult ? 'Chưa có kết quả xét nghiệm' : 'Chưa có bệnh sử',
            message: 'Thông tin sẽ hiển thị tại đây.',
            action: _canEditRecords
                ? PrimaryButton(
                    label: labResult ? 'Thêm xét nghiệm' : 'Thêm bệnh sử',
                    icon: Icons.add,
                    onPressed: _isSavingRecord
                        ? null
                        : () => _editStructuredRecord(labResult: labResult),
                  )
                : null,
          )
        else
          for (final record in records)
            AppCard(
              margin: const EdgeInsets.only(top: AppSpacing.x2),
              child: ListTile(
                title: Text(
                  (record[labResult ? 'test_name' : 'condition'] ?? '')
                      .toString(),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text(
                  labResult
                      ? '${record['result'] ?? ''} ${record['unit'] ?? ''} · ${_formatRecordDate(record['tested_at'])}\nKhoảng tham chiếu: ${record['reference_range'] ?? 'Chưa ghi'}'
                      : '${record['description'] ?? 'Chưa có mô tả'}${record['diagnosed_at'] == null ? '' : '\nNgày chẩn đoán: ${_formatRecordDate(record['diagnosed_at'])}'}',
                  maxLines: 4,
                  overflow: TextOverflow.ellipsis,
                ),
                isThreeLine: true,
                trailing: _canEditRecords
                    ? Wrap(
                        children: [
                          IconButton(
                            tooltip: 'Sửa',
                            onPressed: _isSavingRecord
                                ? null
                                : () => _editStructuredRecord(
                                    labResult: labResult,
                                    existing: record,
                                  ),
                            icon: const Icon(Icons.edit_outlined),
                          ),
                          IconButton(
                            tooltip: 'Xóa',
                            onPressed: _isSavingRecord
                                ? null
                                : () => _deleteStructuredRecord(
                                    labResult: labResult,
                                    record: record,
                                  ),
                            icon: const Icon(Icons.delete_outline),
                          ),
                        ],
                      )
                    : null,
              ),
            ),
      ],
    );
  }

  Widget _recordsSection({required bool allergy}) {
    final records = allergy ? _allergies : _medications;
    final heading = allergy ? 'Dị ứng' : 'Thuốc';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(child: SectionHeader(title: heading)),
            if (_canEditRecords)
              FilledButton.icon(
                onPressed: _isSavingRecord
                    ? null
                    : () => _editRecord(allergy: allergy),
                icon: const Icon(Icons.add),
                label: Text(allergy ? 'Thêm dị ứng' : 'Thêm thuốc'),
              ),
          ],
        ),
        if (!_canEditRecords)
          const Padding(
            padding: EdgeInsets.only(top: AppSpacing.x1),
            child: Text('Hồ sơ này chỉ cho phép xem thông tin y tế.'),
          ),
        if (_isSavingRecord) const LinearProgressIndicator(),
        if (_recordError != null)
          ErrorState(message: _recordError!, onRetry: _loadData)
        else if (_error != null)
          ErrorState(message: _error!, onRetry: _loadData)
        else if (records.isEmpty)
          EmptyState(
            icon: allergy
                ? Icons.warning_amber_outlined
                : Icons.medication_outlined,
            title: allergy ? 'Chưa có thông tin dị ứng' : 'Chưa có thuốc',
            message: allergy
                ? 'Thông tin dị ứng của hồ sơ này sẽ hiển thị tại đây.'
                : 'Danh sách thuốc của hồ sơ này sẽ hiển thị tại đây.',
            action: _canEditRecords
                ? PrimaryButton(
                    label: allergy ? 'Thêm dị ứng' : 'Thêm thuốc',
                    icon: Icons.add,
                    onPressed: _isSavingRecord
                        ? null
                        : () => _editRecord(allergy: allergy),
                  )
                : null,
          )
        else
          for (final record in records)
            AppCard(
              margin: const EdgeInsets.only(top: AppSpacing.x2),
              child: ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(
                  allergy
                      ? record['allergen']?.toString() ?? ''
                      : record['name']?.toString() ?? '',
                ),
                subtitle: Text(
                  allergy
                      ? 'Mức độ: ${medicalRecordEnumLabel(record['severity']?.toString(), fallback: 'Chưa ghi')}'
                            '${record['reaction']?.toString().isNotEmpty == true ? '\nPhản ứng: ${record['reaction']}' : ''}'
                            '${record['is_active'] == false ? '\nKhông còn hoạt động' : ''}'
                      : '${record['dosage']?.toString().isNotEmpty == true ? 'Liều: ${record['dosage']} · ' : ''}'
                            '${record['frequency']?.toString().isNotEmpty == true ? 'Tần suất: ${record['frequency']} · ' : ''}'
                            'Trạng thái: ${medicalRecordEnumLabel(record['status']?.toString())}'
                            '${record['start_date'] == null ? '' : '\nBắt đầu: ${_formatRecordDate(record['start_date'])}'}'
                            '${record['end_date'] == null ? '' : ' · Kết thúc: ${_formatRecordDate(record['end_date'])}'}',
                ),
                isThreeLine: true,
                trailing: _canEditRecords
                    ? Wrap(
                        children: [
                          IconButton(
                            tooltip: 'Sửa',
                            onPressed: _isSavingRecord
                                ? null
                                : () => _editRecord(
                                    allergy: allergy,
                                    existing: record,
                                  ),
                            icon: const Icon(Icons.edit_outlined),
                          ),
                          IconButton(
                            tooltip: 'Xóa',
                            onPressed: _isSavingRecord
                                ? null
                                : () => _deleteRecord(
                                    allergy: allergy,
                                    record: record,
                                  ),
                            icon: const Icon(
                              Icons.delete_outline,
                              color: AppColors.danger,
                            ),
                          ),
                        ],
                      )
                    : null,
              ),
            ),
      ],
    );
  }

  String _documentType(String? type) => switch (type) {
    'PRESCRIPTION' => 'Đơn thuốc',
    'LAB_RESULT' => 'Kết quả xét nghiệm',
    'IMAGING' => 'Chẩn đoán hình ảnh',
    _ => 'Tài liệu khác',
  };

  String _formatRecordDate(dynamic value) {
    final raw = value?.toString() ?? '';
    // Keep the calendar date returned by Django instead of converting a
    // midnight UTC timestamp to the previous local day.
    final date = DateTime.tryParse(
      raw.length >= 10 ? raw.substring(0, 10) : raw,
    );
    if (date == null) return '';
    final day = date.day.toString().padLeft(2, '0');
    final month = date.month.toString().padLeft(2, '0');
    return '$day/$month/${date.year}';
  }

  @override
  Widget build(BuildContext context) {
    final selectableProfiles = _profiles
        .where((profile) => profile['id'] != null)
        .toList(growable: false);

    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        title: Text(
          'Hồ sơ y tế',
          style: Theme.of(context).textTheme.titleLarge,
        ),
        actions: [
          TextButton.icon(
            onPressed: !_canEditRecords || _isUploading
                ? null
                : _uploadDocument,
            icon: _isUploading
                ? const SizedBox.square(
                    dimension: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.add_photo_alternate_outlined),
            label: const Text('Thêm tài liệu'),
          ),
        ],
      ),
      body: SkyBackground(
        child: SafeArea(
          top: false,
          child: RefreshIndicator(
            color: _teal,
            onRefresh: _loadData,
            child: _isLoading
                ? const Center(child: CircularProgressIndicator())
                : ListView(
                    padding: const EdgeInsets.fromLTRB(
                      AppSpacing.x4,
                      AppSpacing.x3,
                      AppSpacing.x4,
                      AppSpacing.x6,
                    ),
                    children: [
                      const ProfileContextBanner(),
                      if (selectableProfiles.isNotEmpty)
                        DropdownButtonFormField<String>(
                          initialValue: _profileId,
                          isExpanded: true,
                          // Menu options have a title and subtitle; let them
                          // size to content. The closed field uses one line.
                          itemHeight: null,
                          decoration: const InputDecoration(
                            labelText: 'Hồ sơ thành viên',
                            prefixIcon: Icon(Icons.person_outline),
                          ),
                          selectedItemBuilder: (context) => selectableProfiles
                              .map(
                                (profile) => Align(
                                  alignment: Alignment.centerLeft,
                                  child: Text(
                                    _profileOptionLabel(profile),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              )
                              .toList(growable: false),
                          items: [
                            for (final profile in selectableProfiles)
                              DropdownMenuItem(
                                value: profile['id'].toString(),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text(
                                      _profileOptionLabel(profile),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                    Text(
                                      profileDemographicSubtitle(profile),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: Theme.of(
                                        context,
                                      ).textTheme.bodySmall,
                                    ),
                                  ],
                                ),
                              ),
                          ],
                          onChanged: _selectProfile,
                        ),
                      MedicalRecordSectionSelector(
                        selectedSection: _section,
                        onSelected: (section) =>
                            setState(() => _section = section),
                      ),
                      const SizedBox(height: AppSpacing.x3),
                      if (_section == 1) _recordsSection(allergy: true),
                      if (_section == 2) _recordsSection(allergy: false),
                      if (_section == 3)
                        _structuredRecordsSection(labResult: true),
                      if (_section == 4)
                        _structuredRecordsSection(labResult: false),
                      if (_section == 0) ...[
                        const SizedBox(height: AppSpacing.x4),
                        const SectionHeader(title: 'Tài liệu y tế'),
                        const SizedBox(height: AppSpacing.x2),
                        if (_error != null)
                          ErrorState(message: _error!, onRetry: _loadData)
                        else if (_documents.isEmpty)
                          EmptyState(
                            icon: Icons.folder_open_outlined,
                            title: 'Chưa có tài liệu y tế',
                            message:
                                'Tải lên đơn thuốc, xét nghiệm hoặc hồ sơ y tế cho thành viên này.',
                            action: PrimaryButton(
                              label: 'Thêm tài liệu',
                              icon: Icons.add,
                              isLoading: _isUploading,
                              onPressed: _canEditRecords && !_isUploading
                                  ? _uploadDocument
                                  : null,
                            ),
                          )
                        else
                          for (final document in _documents) ...[
                            const SizedBox(height: AppSpacing.x2),
                            _DocumentCard(
                              title:
                                  document['title']?.toString() ??
                                  'Tài liệu y tế',
                              type: _documentType(
                                document['document_type']?.toString(),
                              ),
                              description:
                                  document['description']?.toString() ?? '',
                              uploadedAt:
                                  document['uploaded_at']?.toString() ?? '',
                              onPreview: _isImageDocument(document)
                                  ? () => _previewDocument(document)
                                  : null,
                              onDownload: () => _downloadDocument(document),
                              onDelete: _canEditRecords
                                  ? () => _deleteDocument(document)
                                  : null,
                            ),
                          ],
                      ],
                    ],
                  ),
          ),
        ),
      ),
    );
  }

  String _profileOptionLabel(Map<String, dynamic> profile) {
    final name = profileDisplayName(profile);
    final role = profileRoleLabel(profile);
    return role == null ? name : '$name [$role]';
  }
}

class LabHistoryFormDialog extends StatefulWidget {
  const LabHistoryFormDialog({super.key, required this.labResult, this.initial});
  final bool labResult;
  final Map<String, dynamic>? initial;

  @override
  State<LabHistoryFormDialog> createState() => _LabHistoryFormDialogState();
}

class _LabHistoryFormDialogState extends State<LabHistoryFormDialog> {
  static const _otherUnit = '__OTHER__';
  static const _unitOptions = [
    'mmol/L', 'mg/dL', 'g/dL', 'g/L', '%', 'U/L', 'IU/L', 'µmol/L',
    'mEq/L', 'mmHg', '×10^9/L', '×10^12/L', 'ng/mL', 'pg/mL',
  ];
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _name;
  late final TextEditingController _result;
  late final TextEditingController _unit;
  late final TextEditingController _range;
  late final TextEditingController _date;
  late final TextEditingController _notes;
  String? _selectedUnit;

  @override
  void initState() {
    super.initState();
    final row = widget.initial ?? const <String, dynamic>{};
    _name = TextEditingController(
      text: (row[widget.labResult ? 'test_name' : 'condition'] ?? '')
          .toString(),
    );
    _result = TextEditingController(text: (row['result'] ?? '').toString());
    _unit = TextEditingController(text: (row['unit'] ?? '').toString());
    final existingUnit = _unit.text.trim();
    _selectedUnit = existingUnit.isEmpty
        ? ''
        : _unitOptions.contains(existingUnit) ? existingUnit : _otherUnit;
    _range = TextEditingController(
      text: (row['reference_range'] ?? '').toString(),
    );
    final rawDate = row[widget.labResult ? 'tested_at' : 'diagnosed_at']
        ?.toString();
    final parsedDate = DateTime.tryParse(rawDate ?? '');
    _date = TextEditingController(
      text: parsedDate == null
          ? ''
          : '${parsedDate.day.toString().padLeft(2, '0')}/${parsedDate.month.toString().padLeft(2, '0')}/${parsedDate.year}',
    );
    _notes = TextEditingController(
      text: (row[widget.labResult ? 'notes' : 'description'] ?? '').toString(),
    );
  }

  @override
  void dispose() {
    for (final controller in [_name, _result, _unit, _range, _date, _notes]) {
      controller.dispose();
    }
    super.dispose();
  }

  DateTime? _parsedDate() {
    final parts = _date.text.trim().split('/');
    if (parts.length != 3) return null;
    final day = int.tryParse(parts[0]);
    final month = int.tryParse(parts[1]);
    final year = int.tryParse(parts[2]);
    if (day == null || month == null || year == null) return null;
    final date = DateTime(year, month, day);
    return date.day == day && date.month == month && date.year == year
        ? date
        : null;
  }

  String? _validateDate(String? value) {
    if (!widget.labResult && (value?.trim().isEmpty ?? true)) return null;
    return _parsedDate() == null ? 'Nhập ngày theo dạng dd/MM/yyyy.' : null;
  }

  void _submit() {
    if (!_formKey.currentState!.validate()) return;
    final date = _parsedDate();
    final dateOnly = date == null
        ? null
        : '${date.year.toString().padLeft(4, '0')}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';
    Navigator.pop(
      context,
      widget.labResult
          ? <String, dynamic>{
              'visit': null,
              'test_name': _name.text.trim(),
              'result': _result.text.trim().replaceAll(',', '.'),
              'unit': _unit.text.trim(),
              'reference_range': _range.text.trim(),
              'tested_at': '${dateOnly}T00:00:00Z',
              'notes': _notes.text.trim(),
            }
          : <String, dynamic>{
              'condition': _name.text.trim(),
              'description': _notes.text.trim(),
              'diagnosed_at': dateOnly,
            },
    );
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(
      widget.labResult
          ? (widget.initial == null ? 'Thêm xét nghiệm' : 'Sửa xét nghiệm')
          : (widget.initial == null ? 'Thêm bệnh sử' : 'Sửa bệnh sử'),
    ),
    content: Form(
      key: _formKey,
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextFormField(
              controller: _name,
              decoration: InputDecoration(
                labelText: widget.labResult
                    ? 'Tên xét nghiệm'
                    : 'Bệnh nền / tình trạng',
              ),
              validator: (value) => value == null || value.trim().isEmpty
                  ? 'Trường này là bắt buộc.'
                  : null,
            ),
            if (widget.labResult) ...[
              TextFormField(
                controller: _result,
                decoration: const InputDecoration(labelText: 'Kết quả'),
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                validator: (value) =>
                    double.tryParse(
                          (value ?? '').trim().replaceAll(',', '.'),
                        ) ==
                        null
                    ? 'Kết quả phải là số.'
                    : null,
              ),
              DropdownButtonFormField<String>(
                key: const Key('lab-unit-dropdown'),
                initialValue: _selectedUnit,
                decoration: const InputDecoration(labelText: 'Đơn vị'),
                items: [
                  const DropdownMenuItem(value: '', child: Text('Không chọn')),
                  for (final unit in _unitOptions)
                    DropdownMenuItem(value: unit, child: Text(unit)),
                  const DropdownMenuItem(
                    value: _otherUnit,
                    child: Text('Khác'),
                  ),
                ],
                onChanged: (value) => setState(() {
                  _selectedUnit = value;
                  if (value != null && value != _otherUnit && value.isNotEmpty) {
                    _unit.text = value;
                  } else if (value == '') {
                    _unit.clear();
                  }
                }),
              ),
              if (_selectedUnit == _otherUnit)
                TextFormField(
                  key: const Key('lab-custom-unit'),
                  controller: _unit,
                  decoration: const InputDecoration(labelText: 'Đơn vị khác'),
                ),
              TextFormField(
                controller: _range,
                decoration: const InputDecoration(
                  labelText: 'Khoảng tham chiếu',
                  hintText: '3.9-5.5',
                ),
              ),
              const Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  'Nhập khoảng như 3.9-5.5 hoặc một ngưỡng như >= 3.9.',
                ),
              ),
            ] else
              TextFormField(
                controller: _notes,
                decoration: const InputDecoration(labelText: 'Mô tả'),
              ),
            TextFormField(
              controller: _date,
              decoration: InputDecoration(
                labelText: widget.labResult
                    ? 'Ngày xét nghiệm'
                    : 'Ngày chẩn đoán (dd/MM/yyyy, tùy chọn)',
                hintText: widget.labResult ? 'dd/MM/yyyy' : null,
              ),
              validator: _validateDate,
            ),
            if (widget.labResult)
              TextFormField(
                controller: _notes,
                decoration: const InputDecoration(labelText: 'Ghi chú'),
              ),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Hủy'),
      ),
      FilledButton(onPressed: _submit, child: const Text('Lưu')),
    ],
  );
}

class _MedicalRecordFormDialog extends StatefulWidget {
  const _MedicalRecordFormDialog({required this.allergy, this.initial});

  final bool allergy;
  final Map<String, dynamic>? initial;

  @override
  State<_MedicalRecordFormDialog> createState() =>
      _MedicalRecordFormDialogState();
}

class _MedicalRecordFormDialogState extends State<_MedicalRecordFormDialog> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _name;
  late final TextEditingController _reaction;
  late final TextEditingController _notes;
  late final TextEditingController _dosage;
  late final TextEditingController _frequency;
  late final TextEditingController _startDate;
  late final TextEditingController _endDate;
  late final TextEditingController _instructions;
  late String _severity;
  late String _status;
  late bool _active;

  @override
  void initState() {
    super.initState();
    final initial = widget.initial ?? const <String, dynamic>{};
    _name = TextEditingController(
      text: (initial[widget.allergy ? 'allergen' : 'name'] ?? '').toString(),
    );
    _reaction = TextEditingController(
      text: (initial['reaction'] ?? '').toString(),
    );
    _notes = TextEditingController(text: (initial['notes'] ?? '').toString());
    _dosage = TextEditingController(text: (initial['dosage'] ?? '').toString());
    _frequency = TextEditingController(
      text: (initial['frequency'] ?? '').toString(),
    );
    _startDate = TextEditingController(
      text: (initial['start_date'] ?? '').toString(),
    );
    _endDate = TextEditingController(
      text: (initial['end_date'] ?? '').toString(),
    );
    _instructions = TextEditingController(
      text: (initial['instructions'] ?? '').toString(),
    );
    _severity =
        const {'', 'MILD', 'MODERATE', 'SEVERE'}.contains(initial['severity'])
        ? initial['severity'].toString()
        : 'MILD';
    _status =
        const {
          'ACTIVE',
          'COMPLETED',
          'DISCONTINUED',
        }.contains(initial['status'])
        ? initial['status'].toString()
        : 'ACTIVE';
    _active = initial['is_active'] != false;
  }

  @override
  void dispose() {
    for (final controller in [
      _name,
      _reaction,
      _notes,
      _dosage,
      _frequency,
      _startDate,
      _endDate,
      _instructions,
    ]) {
      controller.dispose();
    }
    super.dispose();
  }

  String? _validateDate(String? value) {
    final text = value?.trim() ?? '';
    if (text.isEmpty) return null;
    final parsed = DateTime.tryParse(text);
    if (parsed == null || parsed.toIso8601String().substring(0, 10) != text) {
      return 'Nhập ngày hợp lệ theo dạng YYYY-MM-DD.';
    }
    return null;
  }

  void _submit() {
    if (!_formKey.currentState!.validate()) return;
    if (!widget.allergy) {
      final start = DateTime.tryParse(_startDate.text.trim());
      final end = DateTime.tryParse(_endDate.text.trim());
      if (start != null && end != null && end.isBefore(start)) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Ngày kết thúc không được trước ngày bắt đầu.'),
          ),
        );
        return;
      }
    }
    final result = widget.allergy
        ? <String, dynamic>{
            'allergen': _name.text.trim(),
            'reaction': _reaction.text.trim(),
            'severity': _severity,
            'notes': _notes.text.trim(),
            'is_active': _active,
          }
        : <String, dynamic>{
            'visit': null,
            'name': _name.text.trim(),
            'dosage': _dosage.text.trim(),
            'frequency': _frequency.text.trim(),
            'start_date': _startDate.text.trim().isEmpty
                ? null
                : _startDate.text.trim(),
            'end_date': _endDate.text.trim().isEmpty
                ? null
                : _endDate.text.trim(),
            'instructions': _instructions.text.trim(),
            'status': _status,
          };
    Navigator.pop(context, result);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(
      widget.allergy
          ? (widget.initial == null ? 'Thêm dị ứng' : 'Sửa dị ứng')
          : (widget.initial == null ? 'Thêm thuốc' : 'Sửa thuốc'),
    ),
    content: Form(
      key: _formKey,
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextFormField(
              controller: _name,
              decoration: InputDecoration(
                labelText: widget.allergy ? 'Tác nhân dị ứng' : 'Tên thuốc',
              ),
              validator: (value) => value == null || value.trim().isEmpty
                  ? 'Trường này không được để trống.'
                  : null,
            ),
            if (widget.allergy) ...[
              TextFormField(
                controller: _reaction,
                decoration: const InputDecoration(labelText: 'Phản ứng'),
              ),
              DropdownButtonFormField<String>(
                initialValue: _severity,
                decoration: const InputDecoration(labelText: 'Mức độ'),
                items: const [
                  DropdownMenuItem(value: '', child: Text('Chưa ghi')),
                  DropdownMenuItem(value: 'MILD', child: Text('Nhẹ')),
                  DropdownMenuItem(
                    value: 'MODERATE',
                    child: Text('Trung bình'),
                  ),
                  DropdownMenuItem(value: 'SEVERE', child: Text('Nặng')),
                ],
                onChanged: (value) {
                  if (value != null) setState(() => _severity = value);
                },
              ),
              TextFormField(
                controller: _notes,
                decoration: const InputDecoration(labelText: 'Ghi chú'),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Đang còn dị ứng'),
                value: _active,
                onChanged: (value) => setState(() => _active = value),
              ),
            ] else ...[
              TextFormField(
                controller: _dosage,
                decoration: const InputDecoration(labelText: 'Liều dùng'),
              ),
              TextFormField(
                controller: _frequency,
                decoration: const InputDecoration(labelText: 'Tần suất'),
              ),
              TextFormField(
                controller: _startDate,
                decoration: const InputDecoration(
                  labelText: 'Ngày bắt đầu (YYYY-MM-DD)',
                ),
                validator: _validateDate,
              ),
              TextFormField(
                controller: _endDate,
                decoration: const InputDecoration(
                  labelText: 'Ngày kết thúc (có thể trống)',
                ),
                validator: _validateDate,
              ),
              TextFormField(
                controller: _instructions,
                decoration: const InputDecoration(
                  labelText: 'Hướng dẫn sử dụng',
                ),
              ),
              DropdownButtonFormField<String>(
                initialValue: _status == 'COMPLETED' ? null : _status,
                decoration: const InputDecoration(labelText: 'Trạng thái'),
                hint: _status == 'COMPLETED'
                    ? const Text('Đã hoàn tất (bản ghi cũ)')
                    : null,
                items: const [
                  DropdownMenuItem(value: 'ACTIVE', child: Text('Đang dùng')),
                  DropdownMenuItem(
                    value: 'DISCONTINUED',
                    child: Text('Đã ngừng'),
                  ),
                ],
                onChanged: (value) {
                  if (value != null) setState(() => _status = value);
                },
              ),
            ],
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Hủy'),
      ),
      FilledButton(onPressed: _submit, child: const Text('Lưu')),
    ],
  );
}

class _DocumentMetadataDialog extends StatefulWidget {
  const _DocumentMetadataDialog();

  @override
  State<_DocumentMetadataDialog> createState() =>
      _DocumentMetadataDialogState();
}

class _DocumentMetadataDialogState extends State<_DocumentMetadataDialog> {
  final _formKey = GlobalKey<FormState>();
  final _titleController = TextEditingController();
  final _descriptionController = TextEditingController();
  String _type = 'PRESCRIPTION';

  @override
  void dispose() {
    _titleController.dispose();
    _descriptionController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Thông tin tài liệu'),
    content: Form(
      key: _formKey,
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextFormField(
              controller: _titleController,
              decoration: const InputDecoration(labelText: 'Tên tài liệu'),
              validator: (value) => value == null || value.trim().isEmpty
                  ? 'Nhập tên tài liệu'
                  : null,
            ),
            const SizedBox(height: 12),
            DropdownButtonFormField<String>(
              initialValue: _type,
              decoration: const InputDecoration(labelText: 'Loại tài liệu'),
              items: const [
                DropdownMenuItem(
                  value: 'PRESCRIPTION',
                  child: Text('Đơn thuốc'),
                ),
                DropdownMenuItem(
                  value: 'LAB_RESULT',
                  child: Text('Xét nghiệm'),
                ),
                DropdownMenuItem(
                  value: 'IMAGING',
                  child: Text('Chẩn đoán hình ảnh'),
                ),
                DropdownMenuItem(value: 'OTHER', child: Text('Khác')),
              ],
              onChanged: (value) {
                if (value != null) setState(() => _type = value);
              },
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: _descriptionController,
              decoration: const InputDecoration(
                labelText: 'Ghi chú (tùy chọn)',
              ),
              maxLines: 3,
            ),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Hủy'),
      ),
      FilledButton(
        onPressed: () {
          if (!_formKey.currentState!.validate()) return;
          Navigator.pop(context, (
            title: _titleController.text.trim(),
            type: _type,
            description: _descriptionController.text.trim(),
          ));
        },
        child: const Text('Tiếp tục tải lên'),
      ),
    ],
  );
}

class _DocumentCard extends StatelessWidget {
  const _DocumentCard({
    required this.title,
    required this.type,
    required this.description,
    required this.uploadedAt,
    this.onPreview,
    required this.onDownload,
    required this.onDelete,
  });

  final String title;
  final String type;
  final String description;
  final String uploadedAt;
  final VoidCallback? onPreview;
  final VoidCallback onDownload;
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context) => AppCard(
    padding: const EdgeInsets.all(AppSpacing.x3),
    child: Row(
      children: [
        const CircleAvatar(
          backgroundColor: AppColors.primarySoft,
          child: Icon(Icons.description_outlined, color: AppColors.primary),
        ),
        const SizedBox(width: AppSpacing.x3),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: AppSpacing.x1),
              Text(
                '$type${uploadedAt.isEmpty ? '' : ' · ${uploadedAt.substring(0, uploadedAt.length >= 10 ? 10 : uploadedAt.length)}'}',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              if (description.isNotEmpty) ...[
                const SizedBox(height: AppSpacing.x1),
                Text(
                  description,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ],
          ),
        ),
        IconButton(
          onPressed: onPreview,
          tooltip: 'Xem ảnh',
          icon: const Icon(Icons.zoom_in, color: AppColors.primary),
        ),
        IconButton(
          onPressed: onDownload,
          tooltip: 'Tải xuống',
          icon: const Icon(Icons.download_outlined),
        ),
        IconButton(
          onPressed: onDelete,
          tooltip: 'Xóa tài liệu',
          icon: const Icon(Icons.delete_outline, color: AppColors.danger),
        ),
      ],
    ),
  );
}
