import 'package:app/const/custom_color.dart';
import 'package:app/const/custom_fontweight.dart';
import 'package:app/const/custom_string.dart';
import 'package:app/const/email_validator.dart';
import 'package:app/const/responsive_layout.dart';
import 'package:app/const/user_avatar.dart';
import 'package:app/model/usser_model.dart';
import 'package:app/repo/auth_repo.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

class ProfileScreen extends StatefulWidget {
  const ProfileScreen({super.key});
  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen> {
  final AuthRepo _authRepo = AuthRepo();
  final ImagePicker _picker = ImagePicker();
  UserModel? _currentUser;
  late Future<UserModel> userFuture;
  bool _isUploadingPhoto = false;

  @override
  void initState() {
    super.initState();
    userFuture = loadUser();
  }

  Future<UserModel> loadUser({bool forceRefresh = false}) async {
    final user = await _authRepo.getCurrent(forceRefresh: forceRefresh);
    if (mounted) {
      _currentUser = user;
    }
    return user;
  }

  Future<void> _pickAndUploadPhoto(ImageSource source) async {
    try {
      final XFile? picked = await _picker.pickImage(
        source: source,
        maxWidth: 1024,
        maxHeight: 1024,
        imageQuality: 85,
      );
      if (picked == null || !mounted) return;
      setState(() {
        _isUploadingPhoto = true;
      });
      final updated = await _authRepo.uploadAvatar(picked);
      if (!mounted) return;
      setState(() {
        _currentUser = updated;
        userFuture = Future.value(updated);
      });
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Profile photo updated')),
      );
    } on DioException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            _authRepo.extractErrorMessage(
              e,
              fallback: 'Failed to upload profile photo',
            ),
          ),
        ),
      );
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not pick image')),
      );
    } finally {
      if (mounted) {
        setState(() {
          _isUploadingPhoto = false;
        });
      }
    }
  }

  Future<void> _removePhoto() async {
    setState(() {
      _isUploadingPhoto = true;
    });
    try {
      final updated = await _authRepo.removeAvatar();
      if (!mounted) return;
      setState(() {
        _currentUser = updated;
        userFuture = Future.value(updated);
      });
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Profile photo removed')),
      );
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Failed to remove profile photo')),
      );
    } finally {
      if (mounted) {
        setState(() {
          _isUploadingPhoto = false;
        });
      }
    }
  }

  void _showPhotoOptions(UserModel user) {
    showModalBottomSheet(
      context: context,
      backgroundColor: AppColor.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (sheetCtx) {
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: Icon(Icons.photo_library_outlined, color: AppColor.blue),
                title: const Text('Choose from gallery'),
                onTap: () {
                  Navigator.pop(sheetCtx);
                  _pickAndUploadPhoto(ImageSource.gallery);
                },
              ),
              if (!kIsWeb)
                ListTile(
                  leading: Icon(Icons.camera_alt_outlined, color: AppColor.blue),
                  title: const Text('Take a photo'),
                  onTap: () {
                    Navigator.pop(sheetCtx);
                    _pickAndUploadPhoto(ImageSource.camera);
                  },
                ),
              if (user.avatarUrl != null && user.avatarUrl!.isNotEmpty)
                ListTile(
                  leading: const Icon(Icons.delete_outline, color: Colors.red),
                  title: const Text(
                    'Remove photo',
                    style: TextStyle(color: Colors.red),
                  ),
                  onTap: () {
                    Navigator.pop(sheetCtx);
                    _removePhoto();
                  },
                ),
            ],
          ),
        );
      },
    );
  }

  Future<void> showEditDialog(UserModel currentUser) async {
    final result = await showDialog<_ProfileEditResult>(
      context: context,
      builder: (_) => _EditProfileDialog(user: currentUser),
    );
    if (result == null || !mounted) return;

    try {
      final updated = await _authRepo.updateProfile(
        fullName: result.fullName,
        username: result.username.isNotEmpty ? result.username : null,
        email: result.email,
        about: result.about,
      );
      if (!mounted) return;
      setState(() {
        _currentUser = updated;
        userFuture = Future.value(updated);
      });
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Profile updated')),
      );
    } on DioException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            _authRepo.extractErrorMessage(
              e,
              fallback: 'Failed to update profile',
            ),
          ),
        ),
      );
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Failed to update profile')),
      );
    }
  }

  Widget _buildInfoRow({
    required IconData icon,
    required String label,
    required String value,
  }) {
    return Row(
      children: [
        Container(
          height: 40,
          width: 40,
          decoration: BoxDecoration(
            color: AppColor.buttonBack,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Icon(icon, color: AppColor.blue),
        ),
        const SizedBox(width: 13),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                label,
                style: TextStyle(fontSize: 9, color: AppColor.grey),
              ),
              const SizedBox(height: 4),
              Text(
                value,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: AppFontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColor.white,
      body: FutureBuilder<UserModel>(
        future: userFuture,
        initialData: _currentUser,
        builder: (context, snapshot) {
          final user = _currentUser ?? snapshot.data;
          if (user == null) {
            if (snapshot.connectionState == ConnectionState.waiting) {
              return const Center(child: CircularProgressIndicator());
            }
            if (snapshot.hasError) {
              return Center(
                child: TextButton(
                  onPressed: () {
                    setState(() {
                      _currentUser = null;
                      userFuture = loadUser(forceRefresh: true);
                    });
                  },
                  child: const Text("Unable to load profile. Tap to retry"),
                ),
              );
            }
            return const Center(child: Text("No user Data found"));
          }

          return SafeArea(
            child: SingleChildScrollView(
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              child: ResponsiveContainer(
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 30),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 23),
                        child: Row(
                          children: [
                            Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  AppString.profile,
                                  style: TextStyle(fontSize: 25),
                                ),
                                SizedBox(height: 15),
                              ],
                            ),
                          ],
                        ),
                      ),
                      Divider(height: 1),
                      SizedBox(height: 30),
                      SizedBox(
                        width: double.infinity,
                        child: Column(
                          spacing: 12,
                          crossAxisAlignment: CrossAxisAlignment.center,
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            GestureDetector(
                              onTap: _isUploadingPhoto
                                  ? null
                                  : () => _showPhotoOptions(user),
                              child: Stack(
                                children: [
                                  _isUploadingPhoto
                                      ? const CircleAvatar(
                                          radius: 40,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                          ),
                                        )
                                      : UserAvatar(
                                          avatarUrl: user.avatarUrl,
                                          radius: 40,
                                          isOnline: true,
                                          showOnlineBadge: false,
                                        ),
                                  Positioned(
                                    right: 0,
                                    bottom: 0,
                                    child: Container(
                                      padding: const EdgeInsets.all(5),
                                      decoration: BoxDecoration(
                                        color: AppColor.blue,
                                        shape: BoxShape.circle,
                                        border: Border.all(
                                          color: AppColor.white,
                                          width: 1.5,
                                        ),
                                      ),
                                      child: const Icon(
                                        Icons.camera_alt_outlined,
                                        size: 14,
                                        color: Colors.white,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            Text(user.fullName, style: TextStyle(fontSize: 23)),
                            if (user.username != null &&
                                user.username!.isNotEmpty)
                              Text(
                                '@${user.username}',
                                style: TextStyle(
                                  color: AppColor.blue,
                                  fontSize: 12,
                                  fontWeight: AppFontWeight.w600,
                                ),
                              ),
                            Text(
                              user.email,
                              style:
                                  TextStyle(color: AppColor.grey, fontSize: 10),
                            ),
                            OutlinedButton(
                              style: OutlinedButton.styleFrom(
                                foregroundColor: AppColor.blue,
                                side: BorderSide(color: AppColor.blue, width: 1.5),
                                minimumSize: Size(120, 45),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(9),
                                ),
                                padding: EdgeInsets.symmetric(
                                  horizontal: 20,
                                  vertical: 10,
                                ),
                              ),
                              onPressed: () => showEditDialog(user),
                              child: Text(
                                AppString.edit,
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: AppFontWeight.w600,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      SizedBox(height: 30),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 23),
                        child: Column(
                          children: [
                            Divider(height: 1),
                            SizedBox(height: 15),
                            _buildInfoRow(
                              icon: Icons.person,
                              label: AppString.name,
                              value: user.fullName,
                            ),
                            SizedBox(height: 15),
                            Divider(height: 1),
                            SizedBox(height: 15),
                            _buildInfoRow(
                              icon: Icons.alternate_email,
                              label: 'Username',
                              value: (user.username != null &&
                                      user.username!.isNotEmpty)
                                  ? '@${user.username}'
                                  : 'Not set',
                            ),
                            SizedBox(height: 15),
                            Divider(height: 1),
                            SizedBox(height: 15),
                            _buildInfoRow(
                              icon: Icons.email_outlined,
                              label: AppString.email,
                              value: user.email,
                            ),
                            SizedBox(height: 15),
                            Divider(height: 1),
                            SizedBox(height: 15),
                            _buildInfoRow(
                              icon: Icons.chat_bubble_outline_outlined,
                              label: AppString.about,
                              value: user.about,
                            ),
                            SizedBox(height: 15),
                            Divider(height: 1),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _ProfileEditResult {
  final String fullName;
  final String username;
  final String email;
  final String about;

  const _ProfileEditResult({
    required this.fullName,
    required this.username,
    required this.email,
    required this.about,
  });
}

class _EditProfileDialog extends StatefulWidget {
  final UserModel user;

  const _EditProfileDialog({required this.user});

  @override
  State<_EditProfileDialog> createState() => _EditProfileDialogState();
}

class _EditProfileDialogState extends State<_EditProfileDialog> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _nameController;
  late final TextEditingController _usernameController;
  late final TextEditingController _emailController;
  late final TextEditingController _aboutController;

  @override
  void initState() {
    super.initState();
    _nameController = TextEditingController(text: widget.user.fullName);
    _usernameController =
        TextEditingController(text: widget.user.username ?? '');
    _emailController = TextEditingController(text: widget.user.email);
    _aboutController = TextEditingController(text: widget.user.about);
  }

  @override
  void dispose() {
    _nameController.dispose();
    _usernameController.dispose();
    _emailController.dispose();
    _aboutController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: AppColor.white,
      title: const Text('Edit Profile'),
      content: SingleChildScrollView(
        child: Form(
          key: _formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextFormField(
                controller: _nameController,
                decoration: const InputDecoration(labelText: 'Name'),
                validator: (v) {
                  if (v == null || v.trim().length < 2) {
                    return 'Name must be at least 2 characters';
                  }
                  return null;
                },
              ),
              TextFormField(
                controller: _usernameController,
                decoration: const InputDecoration(
                  labelText: 'Username',
                  hintText: 'e.g. alex_morgan',
                ),
                validator: (v) {
                  final trimmed = v?.trim() ?? '';
                  if (trimmed.isEmpty) return null;
                  if (trimmed.length < 3 ||
                      !RegExp(r'^[a-zA-Z0-9_]+$').hasMatch(trimmed)) {
                    return '3-30 chars: letters, numbers, or _';
                  }
                  return null;
                },
              ),
              TextFormField(
                controller: _emailController,
                keyboardType: TextInputType.emailAddress,
                decoration: const InputDecoration(labelText: 'Email'),
                validator: EmailValidationHelper.validateRegistrationEmail,
              ),
              TextFormField(
                controller: _aboutController,
                decoration: const InputDecoration(labelText: 'About'),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        ElevatedButton(
          onPressed: () {
            if (!_formKey.currentState!.validate()) return;
            Navigator.pop(
              context,
              _ProfileEditResult(
                fullName: _nameController.text.trim(),
                username: _usernameController.text.trim(),
                email: EmailValidationHelper.normalize(_emailController.text),
                about: _aboutController.text.trim(),
              ),
            );
          },
          child: const Text('Save'),
        ),
      ],
    );
  }
}
