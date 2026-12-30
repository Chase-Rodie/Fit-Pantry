import Foundation
import SwiftUI
import FirebaseAuth
import FirebaseFirestore

struct PantryView: View {
    @State private var pantryItems: [PantryItem] = []
    @State private var errorMessage: String? = nil
    @State private var isLoading = true
    @State private var showEditSheet: Bool = false
    @State private var selectedItem: PantryItem?
    @State private var newQuantity: String = ""
    @State private var selectedUnit = "g"
    @State private var isSaving = false


    // Function to fetch pantry items
    private func fetchPantryItems() {
        guard let userID = Auth.auth().currentUser?.uid else {
            errorMessage = "User not authenticated"
            return
        }
        
        isLoading = true
        let db = Firestore.firestore()
            .collection("users")
            .document(userID)
            .collection("pantry")
        
        db.getDocuments { snapshot, error in
            isLoading = false
            
            if let error = error {
                self.errorMessage = "Failed to fetch pantry items: \(error.localizedDescription)"
                return
            }
            
            guard let snapshot = snapshot else {
                self.errorMessage = "No pantry data found"
                return
            }
            
            self.pantryItems = snapshot.documents.compactMap { doc in
                let data = doc.data()
                let id = doc.documentID
                let food_id = data["id"] as? Int ?? 0
                let name = data["name"] as? String ?? "Unknown Item"
                let quantity = data["quantity"] as? Double ?? 0.0
                let unit = data["unit"] as? String ?? "g"
                
                return PantryItem(id: id, food_id: food_id, name: name, quantity: quantity, unit: unit)
                //return PantryItem(id: id, food_id: food_id, name: name, quantity: quantity)
            }
            
            self.errorMessage = nil
        }
    }

    var body: some View {
        NavigationView {
            VStack {
                if isLoading {
                    ProgressView()
                    Text("Loading...")
                        .progressViewStyle(CircularProgressViewStyle())
                        .padding()
                }
                
                if pantryItems.isEmpty {
                    Text("Your pantry is empty")
                        .foregroundColor(.gray)
                        .padding()
                } else {
                    List {
                        ForEach(pantryItems, id: \.id) { item in
                            Button(action: { editQuantity(item) }) {
                                HStack {
                                    Text(item.name)
                                    Spacer()
                                    Text("\(UnitConverter.displayAmount(item.quantity, unit: item.unit))")
                                        .foregroundColor(Color("BackgroundColor"))
                                }
                            }
                        }
                        .onDelete(perform: deletePantryItem)
                    }
                }
                
                if let errorMessage = errorMessage {
                    Text(errorMessage)
                        .foregroundColor(.red)
                        .padding()
                }
                
                Spacer()
                
                NavigationLink(destination: AddFoodView()) {
                    Text("Add Food")
                        .frame(maxWidth: .infinity)
                        .padding()
                        .background(Color("BackgroundColor"))
                        .foregroundColor(.white)
                        .cornerRadius(8)
                        .padding(.horizontal)
                }
            }
            .navigationTitle("My Pantry")
            .onAppear {
                fetchPantryItems()
            }
            .sheet(isPresented: $showEditSheet) {
                VStack {
                    Text(selectedItem?.name ?? "Amount on hand")
                        .font(.headline)
                        .padding()
                    
//                    TextField("Quantity", text: $newQuantity)
//                        .textFieldStyle(RoundedBorderTextFieldStyle())
//                        .keyboardType(.decimalPad)
//                        .padding()
                    
                    HStack {
                        TextField("Quantity", text: $newQuantity)
                            .textFieldStyle(RoundedBorderTextFieldStyle())
                            .keyboardType(.decimalPad)

                        FoodUnitPicker(selection: $selectedUnit, foodName: selectedItem?.name ?? "")
                            .onChange(of: selectedUnit) { oldUnit, newUnit in
                                if let amount = UnitConverter.quantity(from: newQuantity),
                                   let converted = UnitConverter.convert(amount: amount, from: oldUnit, to: newUnit) {
                                    newQuantity = String(converted)
                                    errorMessage = nil
                                } else {
                                    newQuantity = ""
                                    errorMessage = "Enter the amount in the new unit."
                                }
                            }
                    }
                    .padding()
                    
                    if let errorMessage = errorMessage {
                        Text(errorMessage)
                            .foregroundColor(.red)
                            .padding()
                    }
                    
                    HStack {
                        Button(isSaving ? "Saving…" : "Save quantity") {
                            submitAmount()
                        }
                        .disabled(isSaving)
                        .padding()
                        .foregroundColor(Color("Navy"))
                        
                        Spacer()
                        
                        Button("Cancel") {
                            showEditSheet = false
                            errorMessage = nil
                        }
                        .disabled(isSaving)
                        .padding()
                    }
                    .padding()
                }
                .padding()
                .interactiveDismissDisabled(isSaving)
            }
        }
    }

    private func deletePantryItem(at offsets: IndexSet) {
        guard let userID = Auth.auth().currentUser?.uid else {
            errorMessage = "User not authenticated"
            return
        }
        
        for index in offsets {
            let itemToDelete = pantryItems[index]
            let db = Firestore.firestore()
                .collection("users")
                .document(userID)
                .collection("pantry")
                .document(itemToDelete.id)
            
            db.delete { error in
                if let error = error {
                    self.errorMessage = "Failed to delete item: \(error.localizedDescription)"
                } else {
                    self.pantryItems.remove(at: index)
                    self.errorMessage = nil
                }
            }
        }
    }

    private func editQuantity(_ item: PantryItem) {
        selectedItem = item
        selectedUnit = item.unit
        newQuantity = String(item.quantity)
        errorMessage = nil
        showEditSheet = true
    }

    private func submitAmount() {
        guard !isSaving, let item = selectedItem else { return }
        guard let quantity = UnitConverter.quantity(from: newQuantity),
              UnitConverter.isSupported(selectedUnit) else {
            errorMessage = "Enter a quantity greater than zero."
            return
        }
        guard let userID = Auth.auth().currentUser?.uid else {
            errorMessage = "User not authenticated"
            return
        }

        isSaving = true
        errorMessage = nil
        let doc = Firestore.firestore()
            .collection("users")
            .document(userID)
            .collection("pantry")
            .document(item.id)

        doc.setData(["quantity": quantity, "unit": selectedUnit], merge: true) { error in
            DispatchQueue.main.async {
                isSaving = false
                if let error = error {
                    errorMessage = "Couldn't update quantity: \(error.localizedDescription)"
                } else {
                    showEditSheet = false
                    fetchPantryItems()
                }
            }
        }
    }
}

#Preview {
    PantryView()
}
