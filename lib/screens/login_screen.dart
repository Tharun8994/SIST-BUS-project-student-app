import 'package:flutter/material.dart';
import 'package:flutter/cupertino.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:shared_preferences/shared_preferences.dart'; // Added for local caching
import 'dart:convert'; // Added for JSON encoding
import 'dart:ui';
import 'qr_scanner_screen.dart';
import 'driver_qr_scanner_screen.dart';
import 'driver_transmitter_screen.dart';
import '../utils/driver_history_helper.dart';
import '../widgets/driver_updates_list.dart';

class LoginScreen extends StatefulWidget {
  final bool initialDriverMode;

  const LoginScreen({super.key, this.initialDriverMode = false});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _regNoController = TextEditingController();
  final _dobController = TextEditingController();
  final _driverNameController = TextEditingController();
  final _driverPhoneController = TextEditingController();
  final _driverAgeController = TextEditingController();

  bool _isLoading = false;
  bool _obscurePassword = true;
  bool _isDriverMode = false;
  bool _isEditingDriverProfile = false;
  bool _isLaunchingHistoryBus = false;
  Map<String, dynamic>? _savedDriverProfile;
  Map<String, dynamic>? _savedBusAssignment;
  List<Map<String, dynamic>> _driverBusHistory = [];

  @override
  void initState() {
    super.initState();
    _isDriverMode = widget.initialDriverMode;
    _loadDriverCache();
  }

  Future<void> _loadDriverCache() async {
    final prefs = await SharedPreferences.getInstance();
    final rawProfile = prefs.getString('driver_profile');
    final rawAssignment = prefs.getString('driver_bus_assignment');
    final history = await loadDriverBusHistory();

    Map<String, dynamic>? parsedProfile;
    Map<String, dynamic>? parsedAssignment;

    if (rawProfile != null && rawProfile.isNotEmpty) {
      try {
        final decoded = jsonDecode(rawProfile);
        if (decoded is Map<String, dynamic>) parsedProfile = decoded;
      } catch (_) {}
    }
    if (rawAssignment != null && rawAssignment.isNotEmpty) {
      try {
        final decoded = jsonDecode(rawAssignment);
        if (decoded is Map<String, dynamic>) parsedAssignment = decoded;
      } catch (_) {}
    }

    if (!mounted) return;
    setState(() {
      _savedDriverProfile = parsedProfile;
      _savedBusAssignment = parsedAssignment;
      _driverBusHistory = history;
      if (parsedProfile != null) {
        _driverNameController.text = parsedProfile['name']?.toString() ?? '';
        _driverPhoneController.text = parsedProfile['phone']?.toString() ?? '';
        _driverAgeController.text = parsedProfile['age']?.toString() ?? '';
      }
    });
  }

  Future<void> _reuseHistoryBus(Map<String, dynamic> item) async {
    if (_savedDriverProfile == null || _isLaunchingHistoryBus) return;
    setState(() => _isLaunchingHistoryBus = true);

    try {
      String busNumber = item['busNumber']?.toString().trim() ?? '';
      String routeTitle = item['routeTitle']?.toString().trim() ?? '';
      String vehicleNumber = item['vehicleNumber']?.toString().trim() ?? '';
      String timing = item['timing']?.toString().trim() ?? '';
      final passId = item['passId']?.toString().trim() ?? '';
      final passCode = item['passCode']?.toString().trim() ?? '';

      if (passId.isNotEmpty) {
        final passRef = FirebaseFirestore.instance.collection('driver_qr_passes').doc(passId);
        final snap = await passRef.get();
        if (snap.exists) {
          final cloudData = snap.data() ?? {};
          if (cloudData['isActive'] == false) {
            if (mounted) {
              _showErrorDialog(
                'Bus QR Deactivated',
                'This Bus QR Pass was deactivated by Admin. Please scan a new QR code.',
              );
            }
            return;
          }
          busNumber = cloudData['busNumber']?.toString().trim().isNotEmpty == true
              ? cloudData['busNumber'].toString().trim()
              : busNumber;
          routeTitle = cloudData['routeTitle']?.toString().trim() ?? routeTitle;
          vehicleNumber = cloudData['vehicleNumber']?.toString().trim() ?? vehicleNumber;
          timing = cloudData['timing']?.toString().trim() ?? timing;

          final driverAge = _savedDriverProfile!['age'] is int
              ? _savedDriverProfile!['age'] as int
              : (int.tryParse(_savedDriverProfile!['age']?.toString() ?? '') ?? 25);

          await passRef.update({
            'assignedDriverName': _savedDriverProfile!['name']?.toString() ?? '',
            'assignedDriverPhone': _savedDriverProfile!['phone']?.toString() ?? '',
            'assignedDriverAge': driverAge,
            'lastScannedAt': FieldValue.serverTimestamp(),
            'updatedAt': FieldValue.serverTimestamp(),
          });
        }
      }

      final assignment = <String, dynamic>{
        'busId': item['busId']?.toString().isNotEmpty == true
            ? item['busId'].toString()
            : (passId.isNotEmpty ? passId : busNumber),
        'passId': passId,
        'passCode': passCode,
        'busNumber': busNumber,
        'routeTitle': routeTitle,
        'vehicleNumber': vehicleNumber,
        'timing': timing,
      };
      await recordDriverBusUsage(assignment);

      if (!mounted) return;
      Navigator.of(context).pushReplacement(
        MaterialPageRoute(
          builder: (_) => DriverTransmitterScreen(
            driverProfile: _savedDriverProfile!,
            busAssignment: assignment,
          ),
        ),
      );
    } catch (e) {
      if (mounted) _showErrorDialog('Error', e.toString());
    } finally {
      if (mounted) setState(() => _isLaunchingHistoryBus = false);
    }
  }

  Future<void> _saveDriverProfile() async {
    final name = _driverNameController.text.trim();
    final phone = _driverPhoneController.text.trim();
    final age = int.tryParse(_driverAgeController.text.trim());

    if (name.isEmpty) {
      _showErrorDialog('Missing Name', 'Please enter the driver full name.');
      return;
    }
    if (phone.length < 7) {
      _showErrorDialog('Invalid Phone', 'Please enter a valid phone number.');
      return;
    }
    if (age == null || age < 18 || age > 100) {
      _showErrorDialog('Invalid Age', 'Please enter a valid age between 18 and 100.');
      return;
    }

    final profile = <String, dynamic>{
      'name': name,
      'phone': phone,
      'age': age,
    };

    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('driver_profile', jsonEncode(profile));

    if (!mounted) return;
    setState(() {
      _savedDriverProfile = profile;
      _isEditingDriverProfile = false;
    });

    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Driver profile saved locally! Now scan the Bus QR code.')),
    );
  }

  void _showErrorDialog(String title, String message) {
    showDialog(
      context: context,
      builder: (ctx) => Dialog(
        backgroundColor: Colors.transparent,
        elevation: 0,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(24),
          child: BackdropFilter(
            filter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
            child: Container(
              padding: const EdgeInsets.all(24),
              decoration: BoxDecoration(
                color: Colors.white.withOpacity(0.1),
                borderRadius: BorderRadius.circular(24),
                border: Border.all(color: Colors.white.withOpacity(0.3), width: 1),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.warning_amber_rounded, color: Colors.amberAccent, size: 60),
                  const SizedBox(height: 16),
                  Text(
                    title,
                    style: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.bold, letterSpacing: 1),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    message,
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: Colors.white70, fontSize: 14, height: 1.4),
                  ),
                  const SizedBox(height: 24),
                  ElevatedButton(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.white,
                      foregroundColor: Colors.black,
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                      minimumSize: const Size(double.infinity, 48),
                    ),
                    onPressed: () => Navigator.of(ctx).pop(),
                    child: const Text('OKAY', style: TextStyle(fontWeight: FontWeight.bold)),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _login() async {
    final regNo = _regNoController.text.trim();
    final dob = _dobController.text.trim();

    if (regNo.isEmpty || dob.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Please enter Register Number and DOB')),
      );
      return;
    }

    setState(() => _isLoading = true);

    try {
      // Firebase Auth expects an email. We synthesize one using the register number.
      final email = '$regNo@sistcap.com';
      final password = dob; // e.g. 25-07-2005

      final userCredential = await FirebaseAuth.instance.signInWithEmailAndPassword(
        email: email,
        password: password,
      );

      // Fetch user data from Firestore
      final uid = userCredential.user!.uid;
      DocumentSnapshot userDoc = await FirebaseFirestore.instance.collection('students').doc(uid).get();
      
      // Fallback check if it's a staff member instead of a student
      if (!userDoc.exists) {
        userDoc = await FirebaseFirestore.instance.collection('staff').doc(uid).get();
      }

      if (userDoc.exists) {
        final data = userDoc.data() as Map<String, dynamic>;
        
        // Cache the entire JSON map locally so the Home Screen loads instantly with all fields!
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString('userData', jsonEncode(data));
        await prefs.setString('role', data['role']?.toString() ?? 'student');
      }

      if (!mounted) return;
      
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Row(
            children: const [
              Icon(Icons.check_circle_rounded, color: Colors.white, size: 28),
              SizedBox(width: 12),
              Text(
                'Login Successful!', 
                style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 16, letterSpacing: 1),
              ),
            ],
          ),
          backgroundColor: Colors.greenAccent.shade700,
          behavior: SnackBarBehavior.floating,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          margin: const EdgeInsets.all(24),
          elevation: 20,
          duration: const Duration(seconds: 2),
        ),
      );
      
      // BOOM! Take them to the new Home Screen!
      Navigator.of(context).pushReplacementNamed('/home');

    } on FirebaseAuthException catch (e) {
      String title = 'Login Failed';
      String message = e.message ?? 'An unknown error occurred.';
      if (e.code == 'user-not-found' || e.code == 'invalid-credential') {
        title = 'Account Not Found';
        message = 'Invalid Register Number or DOB.\n\nFirst time user? Please scan your ID card to create an account.';
      }
      _showErrorDialog(title, message);
    } catch (e) {
      _showErrorDialog('Error', e.toString());
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  @override
  void dispose() {
    _regNoController.dispose();
    _dobController.dispose();
    _driverNameController.dispose();
    _driverPhoneController.dispose();
    _driverAgeController.dispose();
    super.dispose();
  }

  Widget _buildRoleOption({
    required String label,
    required IconData icon,
    required bool isSelected,
    required VoidCallback onTap,
  }) {
    final contentColor = isSelected ? Colors.black : Colors.white70;
    return Expanded(
      child: GestureDetector(
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOut,
          padding: const EdgeInsets.symmetric(vertical: 11),
          decoration: BoxDecoration(
            color: isSelected ? Colors.white : Colors.transparent,
            borderRadius: BorderRadius.circular(14),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 16, color: contentColor),
              const SizedBox(width: 6),
              Text(
                label,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 1.2,
                  color: contentColor,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black, // Fallback if image fails
      body: Stack(
        children: [
          // 1. Cinematic Background Image (Provided by User)
          Positioned.fill(
            child: Image.asset(
              'assets/images/ADMIN - 2.jpg',
              fit: BoxFit.cover,
              gaplessPlayback: true, // Prevents blinking when routes rebuild!
            ),
          ),
          // 2. Vibrant Background Overlay with very slight blur
          // Apple Glass requires a razor sharp, vibrant background behind it to create the 3D depth effect!
          Positioned.fill(
            child: BackdropFilter(
              filter: ImageFilter.blur(sigmaX: 1.5, sigmaY: 1.5), // Very slight blur as requested
              child: Container(
                color: Colors.black.withOpacity(0.15), // Very slight tint just for contrast
              ),
            ),
          ),
          
          // 3. Liquid Glass Login Form
          SafeArea(
            child: Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.symmetric(horizontal: 24.0, vertical: 20.0),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(40),
                  child: BackdropFilter(
                    filter: ImageFilter.blur(sigmaX: 5.0, sigmaY: 5.0), // Lower blur for more transparency
                    child: Container(
                      padding: const EdgeInsets.all(32.0),
                      decoration: BoxDecoration(
                        // True "Liquid Glass" Volumetric Bevel Gradient!
                        gradient: LinearGradient(
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                          colors: [
                            Colors.white.withOpacity(0.3), // More transparent top glare
                            Colors.white.withOpacity(0.0), // Completely clear center
                            Colors.white.withOpacity(0.0), // Completely clear center
                            Colors.white.withOpacity(0.1), // More transparent bottom glare
                          ],
                          stops: const [0.0, 0.15, 0.85, 1.0], // Pushed strictly to the edges to simulate 3D thickness!
                        ),
                        borderRadius: BorderRadius.circular(40),
                        border: Border.all(
                          color: Colors.white.withOpacity(0.6), // Bright sharp outer rim
                          width: 2.0,
                        ),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withOpacity(0.15), // Elegant drop shadow
                            blurRadius: 20,
                            offset: const Offset(0, 10),
                            spreadRadius: 0,
                          ),
                        ],
                      ),child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          const SizedBox(height: 10),
                          
                          // Custom User Logo (Flawlessly transparent PNG!)
                          Image.asset(
                            'assets/images/OIP-removebg-preview.png',
                            height: 80, // Much smaller, cleaner, Apple-style balance
                            fit: BoxFit.contain,
                            color: Colors.white, // Magically turns the dark blue logo into pure white!
                          ),
                          const SizedBox(height: 16),
                          const Text(
                            'SIST CAP', 
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 28,
                              fontWeight: FontWeight.w900,
                              letterSpacing: 8,
                              color: Colors.white,
                            ),
                          ),
                          const SizedBox(height: 24),

                          // Student / Driver Toggle Pill
                          Container(
                            padding: const EdgeInsets.all(4),
                            decoration: BoxDecoration(
                              color: Colors.black.withValues(alpha: 0.25),
                              borderRadius: BorderRadius.circular(18),
                              border: Border.all(
                                color: Colors.white.withValues(alpha: 0.25),
                                width: 1,
                              ),
                            ),
                            child: Row(
                              children: [
                                _buildRoleOption(
                                  label: 'STUDENT',
                                  icon: Icons.school_rounded,
                                  isSelected: !_isDriverMode,
                                  onTap: () => setState(() => _isDriverMode = false),
                                ),
                                _buildRoleOption(
                                  label: 'DRIVER',
                                  icon: Icons.directions_bus_rounded,
                                  isSelected: _isDriverMode,
                                  onTap: () => setState(() => _isDriverMode = true),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 28),

                          if (!_isDriverMode) ...[
                            // Login Form (Glassmorphism TextFields)
                            TextField(
                              controller: _regNoController,
                              keyboardType: TextInputType.number,
                              style: const TextStyle(color: Colors.white),
                              decoration: InputDecoration(
                                labelText: 'Register Number',
                                labelStyle: TextStyle(color: Colors.white.withOpacity(0.7)),
                                prefixIcon: const Icon(Icons.badge_outlined, color: Colors.white70),
                                filled: true,
                                fillColor: Colors.black.withOpacity(0.2),
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(16),
                                  borderSide: BorderSide.none,
                                ),
                                focusedBorder: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(16),
                                  borderSide: BorderSide(color: Colors.white.withOpacity(0.5), width: 1.5),
                                ),
                              ),
                            ),
                            const SizedBox(height: 20),
                            TextField(
                              controller: _dobController,
                              obscureText: _obscurePassword,
                              style: const TextStyle(color: Colors.white),
                              decoration: InputDecoration(
                                labelText: 'Date of Birth (Password)',
                                labelStyle: TextStyle(color: Colors.white.withOpacity(0.7)),
                                hintText: 'DD-MM-YYYY',
                                hintStyle: TextStyle(color: Colors.white.withOpacity(0.3)),
                                prefixIcon: const Icon(Icons.calendar_month_outlined, color: Colors.white70),
                                suffixIcon: IconButton(
                                  icon: Icon(
                                    _obscurePassword ? Icons.visibility_off : Icons.visibility,
                                    color: Colors.white70,
                                  ),
                                  onPressed: () {
                                    setState(() {
                                      _obscurePassword = !_obscurePassword;
                                    });
                                  },
                                ),
                                filled: true,
                                fillColor: Colors.black.withOpacity(0.2),
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(16),
                                  borderSide: BorderSide.none,
                                ),
                                focusedBorder: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(16),
                                  borderSide: BorderSide(color: Colors.white.withOpacity(0.5), width: 1.5),
                                ),
                              ),
                            ),
                            const SizedBox(height: 32),

                            // Login Button
                            SizedBox(
                              height: 50, // Slightly reduced height to make it less bulky
                              child: ElevatedButton(
                                onPressed: _isLoading ? null : _login,
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: Colors.white,
                                  foregroundColor: Colors.black,
                                  elevation: 0,
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(16),
                                  ),
                                ),
                                child: _isLoading 
                                  ? const CircularProgressIndicator(color: Colors.black)
                                  : const Text('LOGIN', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w900, letterSpacing: 2)),
                              ),
                            ),
                            
                            const SizedBox(height: 32),
                            
                            Row(
                              children: [
                                Expanded(child: Divider(color: Colors.white.withOpacity(0.2))),
                                Padding(
                                  padding: const EdgeInsets.symmetric(horizontal: 16.0),
                                  child: Text('OR', style: TextStyle(color: Colors.white.withOpacity(0.5), fontWeight: FontWeight.bold)),
                                ),
                                Expanded(child: Divider(color: Colors.white.withOpacity(0.2))),
                              ],
                            ),
                            
                            const SizedBox(height: 32),

                            // Scan ID Card Button (Glass Outline)
                            SizedBox(
                              height: 50, // Matched height with Login button
                              child: OutlinedButton.icon(
                                onPressed: () {
                                  Navigator.of(context).push(
                                    MaterialPageRoute(builder: (_) => const QRScannerScreen()),
                                  );
                                },
                                icon: const Icon(Icons.qr_code_scanner, size: 22, color: Colors.white),
                                label: const FittedBox(
                                  fit: BoxFit.scaleDown,
                                  child: Text(
                                    'SCAN ID TO REGISTER OR LOGIN', // Removed "CARD" so it fits nicely
                                    style: TextStyle(fontSize: 14, fontWeight: FontWeight.w900, letterSpacing: 1, color: Colors.white)
                                  ),
                                ),
                                style: OutlinedButton.styleFrom(
                                  foregroundColor: Colors.white,
                                  side: BorderSide(color: Colors.white.withOpacity(0.4), width: 1.5),
                                  backgroundColor: Colors.white.withOpacity(0.1),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(16),
                                  ),
                                ),
                              ),
                            ),
                          ] else ...[
                            if (_savedDriverProfile == null || _isEditingDriverProfile) ...[
                              Text(
                                _savedDriverProfile == null
                                    ? 'CREATE DRIVER PROFILE'
                                    : 'EDIT DRIVER PROFILE',
                                textAlign: TextAlign.center,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 13,
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: 1.5,
                                ),
                              ),
                              const SizedBox(height: 6),
                              Text(
                                'Saved locally on this phone and attached automatically when you scan a Bus QR.',
                                textAlign: TextAlign.center,
                                style: TextStyle(color: Colors.white.withValues(alpha: 0.7), fontSize: 12),
                              ),
                              const SizedBox(height: 18),
                              TextField(
                                controller: _driverNameController,
                                textCapitalization: TextCapitalization.words,
                                style: const TextStyle(color: Colors.white),
                                decoration: InputDecoration(
                                  labelText: 'Driver Name',
                                  labelStyle: TextStyle(color: Colors.white.withValues(alpha: 0.7)),
                                  prefixIcon: const Icon(Icons.person_outline_rounded, color: Colors.white70),
                                  filled: true,
                                  fillColor: Colors.black.withValues(alpha: 0.22),
                                  border: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(16),
                                    borderSide: BorderSide.none,
                                  ),
                                ),
                              ),
                              const SizedBox(height: 14),
                              TextField(
                                controller: _driverPhoneController,
                                keyboardType: TextInputType.phone,
                                style: const TextStyle(color: Colors.white),
                                decoration: InputDecoration(
                                  labelText: 'Phone Number',
                                  labelStyle: TextStyle(color: Colors.white.withValues(alpha: 0.7)),
                                  prefixIcon: const Icon(Icons.phone_outlined, color: Colors.white70),
                                  filled: true,
                                  fillColor: Colors.black.withValues(alpha: 0.22),
                                  border: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(16),
                                    borderSide: BorderSide.none,
                                  ),
                                ),
                              ),
                              const SizedBox(height: 14),
                              TextField(
                                controller: _driverAgeController,
                                keyboardType: TextInputType.number,
                                style: const TextStyle(color: Colors.white),
                                decoration: InputDecoration(
                                  labelText: 'Age',
                                  labelStyle: TextStyle(color: Colors.white.withValues(alpha: 0.7)),
                                  prefixIcon: const Icon(Icons.cake_outlined, color: Colors.white70),
                                  filled: true,
                                  fillColor: Colors.black.withValues(alpha: 0.22),
                                  border: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(16),
                                    borderSide: BorderSide.none,
                                  ),
                                ),
                              ),
                              const SizedBox(height: 22),
                              SizedBox(
                                height: 50,
                                child: ElevatedButton.icon(
                                  onPressed: _saveDriverProfile,
                                  icon: const Icon(Icons.save_rounded, size: 20),
                                  label: const Text(
                                    'SAVE PROFILE & CONTINUE',
                                    style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w900, letterSpacing: 1),
                                  ),
                                  style: ElevatedButton.styleFrom(
                                    backgroundColor: Colors.white,
                                    foregroundColor: Colors.black,
                                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                                  ),
                                ),
                              ),
                              if (_savedDriverProfile != null) ...[
                                const SizedBox(height: 10),
                                TextButton(
                                  onPressed: () => setState(() => _isEditingDriverProfile = false),
                                  child: const Text('Cancel', style: TextStyle(color: Colors.white70)),
                                ),
                              ],
                            ] else ...[
                              Container(
                                padding: const EdgeInsets.all(16),
                                decoration: BoxDecoration(
                                  color: Colors.black.withValues(alpha: 0.25),
                                  borderRadius: BorderRadius.circular(20),
                                  border: Border.all(color: Colors.white.withValues(alpha: 0.25)),
                                ),
                                child: Row(
                                  children: [
                                    Container(
                                      width: 44,
                                      height: 44,
                                      decoration: BoxDecoration(
                                        color: Colors.white.withValues(alpha: 0.18),
                                        borderRadius: BorderRadius.circular(14),
                                      ),
                                      alignment: Alignment.center,
                                      child: Text(
                                        (_savedDriverProfile!['name']?.toString() ?? 'D').isNotEmpty
                                            ? _savedDriverProfile!['name'].toString()[0].toUpperCase()
                                            : 'D',
                                        style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w900, fontSize: 18),
                                      ),
                                    ),
                                    const SizedBox(width: 12),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            _savedDriverProfile!['name']?.toString() ?? 'Driver',
                                            style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 15),
                                          ),
                                          const SizedBox(height: 2),
                                          Text(
                                            '📞 ${_savedDriverProfile!['phone']} · Age ${_savedDriverProfile!['age']}',
                                            style: const TextStyle(color: Colors.white70, fontSize: 12.5),
                                          ),
                                        ],
                                      ),
                                    ),
                                    IconButton(
                                      tooltip: 'Edit Profile',
                                      onPressed: () => setState(() => _isEditingDriverProfile = true),
                                      icon: const Icon(Icons.edit_rounded, color: Colors.white70, size: 20),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(height: 18),
                              SizedBox(
                                height: 52,
                                child: ElevatedButton.icon(
                                  onPressed: () {
                                    Navigator.of(context).push(
                                      MaterialPageRoute(
                                        builder: (_) => DriverQrScannerScreen(
                                          driverProfile: _savedDriverProfile!,
                                        ),
                                      ),
                                    );
                                  },
                                  icon: const Icon(Icons.qr_code_scanner_rounded, size: 22),
                                  label: const FittedBox(
                                    fit: BoxFit.scaleDown,
                                    child: Text(
                                      'SCAN BUS QR TO START GPS',
                                      style: TextStyle(fontSize: 14, fontWeight: FontWeight.w900, letterSpacing: 1),
                                    ),
                                  ),
                                  style: ElevatedButton.styleFrom(
                                    backgroundColor: Colors.white,
                                    foregroundColor: Colors.black,
                                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                                  ),
                                ),
                              ),
                              if (_driverBusHistory.isNotEmpty) ...[
                                const SizedBox(height: 22),
                                Row(
                                  children: [
                                    const Icon(Icons.history_rounded, color: Colors.white70, size: 16),
                                    const SizedBox(width: 6),
                                    Text(
                                      'PREVIOUS BUSES (TAP TO TRANSMIT)',
                                      style: TextStyle(
                                        color: Colors.white.withValues(alpha: 0.78),
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w800,
                                        letterSpacing: 0.8,
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 10),
                                ..._driverBusHistory.map((item) {
                                  final bNum = item['busNumber']?.toString() ?? 'BUS';
                                  final rTitle = item['routeTitle']?.toString() ?? '';
                                  final vPlate = item['vehicleNumber']?.toString() ?? '';
                                  final lastMs = (item['lastUsedMs'] as num?)?.toInt() ?? 0;
                                  final distM = (item['distanceMeters'] as num?)?.toDouble() ?? 0.0;
                                  final distText = distM >= 1000
                                      ? '${(distM / 1000).toStringAsFixed(1)} km'
                                      : (distM > 0 ? '${distM.toStringAsFixed(0)} m' : '');
                                  final metaParts = [
                                    if (rTitle.isNotEmpty) rTitle,
                                    if (vPlate.isNotEmpty) vPlate,
                                    if (distText.isNotEmpty) distText,
                                    formatRelativeMs(lastMs),
                                  ];

                                  return Container(
                                    margin: const EdgeInsets.only(bottom: 10),
                                    decoration: BoxDecoration(
                                      color: Colors.black.withValues(alpha: 0.28),
                                      borderRadius: BorderRadius.circular(16),
                                      border: Border.all(color: Colors.white.withValues(alpha: 0.18)),
                                    ),
                                    child: InkWell(
                                      borderRadius: BorderRadius.circular(16),
                                      onTap: _isLaunchingHistoryBus ? null : () => _reuseHistoryBus(item),
                                      child: Padding(
                                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                                        child: Row(
                                          children: [
                                            Container(
                                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                              decoration: BoxDecoration(
                                                color: Colors.greenAccent.withValues(alpha: 0.16),
                                                borderRadius: BorderRadius.circular(10),
                                              ),
                                              child: Text(
                                                bNum,
                                                style: const TextStyle(
                                                  color: Colors.greenAccent,
                                                  fontWeight: FontWeight.w900,
                                                  fontSize: 13,
                                                ),
                                              ),
                                            ),
                                            const SizedBox(width: 10),
                                            Expanded(
                                              child: Column(
                                                crossAxisAlignment: CrossAxisAlignment.start,
                                                children: [
                                                  Text(
                                                    metaParts.join(' · '),
                                                    maxLines: 2,
                                                    overflow: TextOverflow.ellipsis,
                                                    style: TextStyle(
                                                      color: Colors.white.withValues(alpha: 0.88),
                                                      fontSize: 12,
                                                      fontWeight: FontWeight.w600,
                                                    ),
                                                  ),
                                                ],
                                              ),
                                            ),
                                            const SizedBox(width: 6),
                                            IconButton(
                                              tooltip: 'Remove from history',
                                              padding: EdgeInsets.zero,
                                              constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                                              onPressed: () async {
                                                final updated = await removeDriverBusHistoryItem(
                                                  item['busId']?.toString() ?? '',
                                                );
                                                if (mounted) setState(() => _driverBusHistory = updated);
                                              },
                                              icon: const Icon(Icons.close_rounded, color: Colors.white54, size: 17),
                                            ),
                                            const Icon(Icons.play_circle_fill_rounded, color: Colors.greenAccent, size: 24),
                                          ],
                                        ),
                                      ),
                                    ),
                                  );
                                }),
                              ] else if (_savedBusAssignment != null &&
                                  (_savedBusAssignment!['busNumber']?.toString().isNotEmpty ?? false)) ...[
                                const SizedBox(height: 12),
                                SizedBox(
                                  height: 48,
                                  child: OutlinedButton.icon(
                                    onPressed: () => _reuseHistoryBus(_savedBusAssignment!),
                                    icon: const Icon(Icons.directions_bus_rounded, color: Colors.greenAccent, size: 20),
                                    label: Text(
                                      'RESUME ${_savedBusAssignment!['busNumber']}',
                                      style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800),
                                    ),
                                    style: OutlinedButton.styleFrom(
                                      side: BorderSide(color: Colors.greenAccent.withValues(alpha: 0.65), width: 1.5),
                                      backgroundColor: Colors.black.withValues(alpha: 0.25),
                                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                                    ),
                                  ),
                                ),
                              ],

                              const SizedBox(height: 20),
                              Row(
                                children: [
                                  const Icon(Icons.campaign_rounded, color: Color(0xFF5AC8FA), size: 16),
                                  const SizedBox(width: 6),
                                  Text(
                                    'ADMIN DRIVER UPDATES',
                                    style: TextStyle(
                                      color: Colors.white.withValues(alpha: 0.78),
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w800,
                                      letterSpacing: 0.8,
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 10),
                              DriverUpdatesList(
                                currentBusNumber: _savedBusAssignment?['busNumber']?.toString(),
                                darkTheme: false,
                                shrinkWrap: true,
                              ),
                            ],
                          ],
                          const SizedBox(height: 10),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
