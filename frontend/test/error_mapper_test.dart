import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/error_mapper.dart';

void main() {
  group('ErrorMapper.toUserMessage', () {
    test('translates serializer defaults', () {
      expect(ErrorMapper.toUserMessage('This field is required.'), 'Trường này là bắt buộc.');
      expect(ErrorMapper.toUserMessage('This field may not be blank.'), 'Trường này không được để trống.');
      expect(ErrorMapper.toUserMessage('Enter a valid email address.'), 'Địa chỉ email không hợp lệ.');
    });

    test('translates authentication and permission errors', () {
      expect(ErrorMapper.toUserMessage('Authentication credentials were not provided.'), 'Vui lòng đăng nhập để tiếp tục.');
      expect(ErrorMapper.toUserMessage('You do not have permission to perform this action.'), 'Bạn không có quyền thực hiện thao tác này.');
      expect(ErrorMapper.toUserMessage('Not found.'), 'Không tìm thấy dữ liệu.');
    });

    test('translates password validation messages', () {
      expect(ErrorMapper.toUserMessage('The password is too similar to the email.'), contains('Mật khẩu quá giống'));
      expect(ErrorMapper.toUserMessage('This password is too short. It must contain at least 8 characters.'), contains('ít nhất 8 ký tự'));
      expect(ErrorMapper.toUserMessage('This password is too common.'), contains('quá phổ biến'));
    });

    test('preserves Vietnamese and safely maps unknown English errors', () {
      expect(ErrorMapper.toUserMessage('Mật khẩu xác nhận không khớp.'), 'Mật khẩu xác nhận không khớp.');
      expect(ErrorMapper.toUserMessage('Unexpected backend validation error.'), 'Đã xảy ra lỗi. Vui lòng kiểm tra thông tin và thử lại.');
      expect(ErrorMapper.toUserMessage(null), 'Đã xảy ra lỗi. Vui lòng kiểm tra thông tin và thử lại.');
    });
  });
}
