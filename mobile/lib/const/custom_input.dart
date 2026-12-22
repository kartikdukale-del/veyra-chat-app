import 'package:app/const/custom_color.dart';
import 'package:app/const/custom_fontweight.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

class CustomInput extends StatefulWidget {
  final String? text;
  final String? hintText;
  final IconData? prefixicon;
  final double? border;
  final Color? prefixIconColor;
  final double? height;
  final double? width;
  final double? fontsize;
  final VoidCallback? onTap;
  final BorderSide? borderSide;
  final String? Function(String?)? validator;
  final TextEditingController? controller;
  final bool obscureText;
  final bool autofocus;
  final ValueChanged<String>? onChanged;
  final TextInputType? keyboardType;
  final List<TextInputFormatter>? inputFormatters;
  final int? maxLength;

  const CustomInput({
    super.key,
    this.text,
    this.hintText,
    this.prefixIconColor,
    this.prefixicon,
    this.border,
    this.height,
    this.width,
    this.fontsize,
    this.borderSide,
    this.autofocus = false,
    this.controller,
    this.obscureText = false,
    this.onTap,
    this.validator,
    this.onChanged,
    this.keyboardType,
    this.inputFormatters,
    this.maxLength,
  });

  @override
  State<CustomInput> createState() => _CustomInputState();
}

class _CustomInputState extends State<CustomInput> {
  late bool _isObscured;

  @override
  void initState() {
    super.initState();
    _isObscured = widget.obscureText;
  }

  @override
  void didUpdateWidget(covariant CustomInput oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.obscureText != widget.obscureText) {
      _isObscured = widget.obscureText;
    }
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: widget.height,
      width: widget.width,
      child: TextFormField(
        controller: widget.controller,
        autofocus: widget.autofocus,
        onChanged: widget.onChanged,
        validator: widget.validator,
        obscureText: widget.obscureText ? _isObscured : false,
        keyboardType: widget.keyboardType,
        inputFormatters: widget.inputFormatters,
        maxLength: widget.maxLength,
        decoration: InputDecoration(
          isDense: true,
          counterText: widget.maxLength != null ? '' : null,
          prefixIcon: widget.prefixicon != null
              ? Icon(
                  widget.prefixicon,
                  color: widget.prefixIconColor ?? AppColor.grey,
                )
              : null,
          suffixIcon: widget.obscureText
              ? IconButton(
                  tooltip: _isObscured ? 'Show password' : 'Hide password',
                  icon: Icon(
                    _isObscured
                        ? Icons.visibility_off_outlined
                        : Icons.visibility_outlined,
                    color: AppColor.grey,
                  ),
                  onPressed: () {
                    setState(() {
                      _isObscured = !_isObscured;
                    });
                  },
                )
              : null,
          hintText: widget.hintText ?? "you@example.com",
          hintStyle: TextStyle(
            fontSize: widget.fontsize ?? 13,
            color: AppColor.grey,
            fontWeight: AppFontWeight.bold,
          ),
          contentPadding:
              const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
          errorBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
          ),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
          ),
          enabledBorder: OutlineInputBorder(
            borderSide: BorderSide(color: AppColor.bordercolor),
            borderRadius: BorderRadius.circular(12),
          ),
          focusedBorder: OutlineInputBorder(
            borderSide: BorderSide(color: AppColor.blue),
            borderRadius: BorderRadius.circular(12),
          ),
        ),
      ),
    );
  }
}
